import Foundation

public struct BackupFolderStatus: Identifiable, Sendable {
    public let job: BackupJob
    public let mapping: FolderMapping?
    public let snapshot: BackupPresentation
    public let engine: SyncEngine
    public var id: UUID { job.id }
    public var title: String { mapping?.folder ?? job.target.lastPathComponent }
}

public struct BackupDiskStatus: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let mount: URL?
    public var isConnected: Bool { mount != nil }
}

public struct CoordinatorPresentation: Sendable {
    public let folders: [BackupFolderStatus]
    public let disks: [BackupDiskStatus]
    public let followingSeconds: Double?
    public let running: UUID?
    public let busy: Bool
    public let diskProgress: [String: SyncProgress]
    public let media: [String: StorageMedium]
    public let askOnConnect: Bool
    public let backupPrompts: [BackupPrompt]
    public let connectedDisks: Set<String>
}

public struct BackupPrompt: Identifiable, Sendable {
    public let id: UUID
    public let volumeID: String
    public let volumeName: String
    public let folderCount: Int
}

public actor BackupCoordinator {
    public nonisolated let legacy: SyncEngine

    private struct Binding: Codable, Sendable {
        let id: UUID
        let volumeID: String
        var mount: URL
        let bookmark: Data?
        var jobs: [UUID]
    }

    private struct Replacement: Codable {
        let job: UUID
        let set: UUID?
        let volumeID: String
    }

    private struct PendingSetup: Codable {
        var replacing: Replacement? = nil
        let binding: Binding
        let revision: Int64
        let jobs: [BackupJob]
    }

    private struct Draft {
        let replacing: Replacement?
        let preview: BackupSetupPreview
        let access: Scope
        let current: BackupSet?
        let sources: [UUID: (Scope, String)]
    }

    private enum ConnectionDecision: Equatable {
        case waiting(UUID), later, allowed
    }

    private struct Connection {
        var mount: URL
        var decision: ConnectionDecision
    }

    private let root: URL
    private let queue = DispatchQueue(label: "backupgenius.disk", qos: .utility)
    private let allowInternal: Bool
    private let monitor: Bool
    private let prepareEjection: @Sendable (URL) throws -> DiskEjectAction
    private let interrupt: (@Sendable (SetInterruption) throws -> Void)?
    private var host = UUID()
    private var started = false
    private var closing = false
    private var bindings: [UUID: Binding] = [:]
    private var sets: [UUID: BackupSet] = [:]
    private var stores: [UUID: BackupSetStore] = [:]
    private var engines: [UUID: SyncEngine] = [:]
    private var observers: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var continuations: [UUID: AsyncStream<CoordinatorPresentation>.Continuation] = [:]
    private var draft: Draft?
    private var busy = false
    private var followingSeconds: Double?
    private var running: UUID?
    private var paused = false
    private var refreshRequested = false
    private var diskRefreshTask: Task<Void, Never>?
    private var disconnectedDisks = Set<String>()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var automatic: [UUID: Bool] = [:]
    private var confirmed: [String: Bool] = [:]
    private var connections: [String: Connection] = [:]
    private var askOnConnect = true
    private var automaticTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var ejectedVolumes: [String: URL] = [:]
    private var diskProgress: [String: SyncProgress] = [:]
    private var media: [String: StorageMedium] = [:]

    public init(storage: URL) {
        root = storage
        allowInternal = false
        monitor = true
        prepareEjection = BackupDisk.prepare
        interrupt = nil
        legacy = SyncEngine(storage: storage, allowInternal: false, monitor: true, queue: queue)
    }

    init(storage: URL, monitor: Bool = false, prepareEjection: @escaping @Sendable (URL) throws -> DiskEjectAction = BackupDisk.prepare,
         interruption: (@Sendable (SetInterruption) throws -> Void)? = nil) {
        root = storage
        allowInternal = true
        self.monitor = monitor
        self.prepareEjection = prepareEjection
        interrupt = interruption
        legacy = SyncEngine(storage: storage, allowInternal: true, monitor: monitor, queue: queue)
    }

    private var directory: URL { root.appending(path: "collections", directoryHint: .isDirectory) }
    private var mediaURL: URL { root.appending(path: "storage-media.json") }
    private var askOnConnectURL: URL { root.appending(path: "ask-on-connect.json") }
    private func local(_ id: UUID) -> URL { directory.appending(path: id.uuidString, directoryHint: .isDirectory) }
    private func jobsDirectory(_ id: UUID, _ job: UUID) -> URL {
        local(id).appending(path: job.uuidString, directoryHint: .isDirectory)
    }

    public func start() async throws {
        guard !started else { return }
        started = true
        busy = true
        defer { endOperation() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        host = try SyncEngine.hostID(at: root.appending(path: "host-id"))
        if let saved = try? Data(contentsOf: mediaURL) { media = try JSONDecoder().decode([String: StorageMedium].self, from: saved) }
        if let saved = try? Data(contentsOf: askOnConnectURL) { askOnConnect = try JSONDecoder().decode(Bool.self, from: saved) }
        try await legacy.coordinate { [weak self] verify in Task { await self?.enqueue(nil, verify: verify) } }
        observe(legacy)
        await legacy.setMediumOverrides(media)
        try? await legacy.start(connect: false)
        for location in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: location.lastPathComponent) else { continue }
            let url = location.appending(path: "set.json")
            let pending = try loadPending(id)
            if FileManager.default.fileExists(atPath: url.path) {
                let saved = try JSONDecoder().decode(Binding.self, from: Data(contentsOf: url))
                guard saved.id == id else { throw BackupError.message("本机备份集合标识不符") }
                bindings[id] = saved
                if let data = try? Data(contentsOf: location.appending(path: "layout.json")) {
                    sets[id] = try? JSONDecoder().decode(BackupSet.self, from: data)
                }
                await loadEngines(saved)
            } else if let pending, pending.binding.id == id {
                bindings[id] = pending.binding
            }
        }
        await refreshDisks()
    }

    private var allEngines: [SyncEngine] { [legacy] + Array(engines.values) }

    public func engine(for id: UUID) -> SyncEngine? {
        legacy.presentation.job?.id == id ? legacy : engines[id]
    }

    private var folderStatuses: [BackupFolderStatus] {
        allEngines.compactMap { engine -> BackupFolderStatus? in
            let snapshot = engine.presentation
            guard let job = snapshot.job else { return nil }
            let mapping = job.setID.flatMap { sets[$0]?.mappings.first(where: { $0.job == job.id }) }
            return BackupFolderStatus(job: job, mapping: mapping, snapshot: snapshot, engine: engine)
        }
    }

    public var presentation: CoordinatorPresentation {
        let folders = folderStatuses.sorted { lhs, rhs in
            if lhs.job.setID == nil { return rhs.job.setID != nil }
            if rhs.job.setID == nil { return false }
            return (lhs.job.volumeName, lhs.title, lhs.id.uuidString) < (rhs.job.volumeName, rhs.title, rhs.id.uuidString)
        }
        let prompts = connections.compactMap { disk, connection -> BackupPrompt? in
            guard case let .waiting(token) = connection.decision else { return nil }
            let count = writableFolders(folders, on: disk).filter { $0.snapshot.progress.needsTargetSelection != true }.count
            guard count > 0 else { return nil }
            return BackupPrompt(id: token, volumeID: disk, volumeName: connection.mount.lastPathComponent, folderCount: count)
        }.sorted { ($0.volumeName, $0.id.uuidString) < ($1.volumeName, $1.id.uuidString) }
        let disks = Dictionary(grouping: folders, by: { $0.job.volumeID.uppercased() }).map { id, members in
            let volume = members.compactMap(\.snapshot.volume).first
            let mount = disconnectedDisks.contains(id) || ejectedVolumes[id] != nil ? nil : (connections[id]?.mount ?? volume?.mount)
            let name = (mount == volume?.mount ? volume?.name : nil) ?? mount?.lastPathComponent ?? members[0].job.volumeName
            return BackupDiskStatus(id: id, name: name, mount: mount)
        }.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
        return CoordinatorPresentation(folders: folders, disks: disks, followingSeconds: followingSeconds, running: running, busy: busy,
                                       diskProgress: diskProgress, media: media, askOnConnect: askOnConnect,
                                       backupPrompts: prompts, connectedDisks: Set(disks.filter(\.isConnected).map(\.id)))
    }

    public func updates() -> AsyncStream<CoordinatorPresentation> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.yield(presentation)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { continuations.removeValue(forKey: id) }

    private func observe(_ engine: SyncEngine) {
        observers[ObjectIdentifier(engine)] = Task { [weak self] in
            for await _ in engine.updates() {
                guard let self else { return }
                await self.queuePublication()
            }
        }
    }

    private func queuePublication() {
        guard progressTask == nil else { return }
        progressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { await self?.publishProgress() }
        }
    }

    private func publishProgress() {
        progressTask = nil
        if !busy && !refreshRequested { offerLegacyConnection() }
        publish()
    }

    private func publish() {
        let snapshot = presentation
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private func beginOperation() throws {
        guard !busy, !closing else { throw BackupError.message("请等待当前备份操作完成") }
        busy = true
        publish()
    }

    private func endOperation() {
        running = nil
        busy = false
        publish()
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
        if refreshRequested { scheduleDiskRefresh() }
        else { scheduleAutomatic() }
    }

    private func pendingURL(_ id: UUID) -> URL { local(id).appending(path: "pending.json") }

    private func loadPending(_ id: UUID) throws -> PendingSetup? {
        let url = pendingURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(PendingSetup.self, from: Data(contentsOf: url))
    }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private func finalize(_ pending: PendingSetup, set: BackupSet) async throws {
        guard set.id == pending.binding.id, set.revision >= pending.revision,
              Set(pending.binding.jobs).isSubset(of: Set(set.mappings.map(\.job))) else {
            throw BackupError.message("磁盘上的映射与待保存的任务不符")
        }
        for job in pending.jobs {
            let url = jobsDirectory(set.id, job.id).appending(path: "job.json")
            if !FileManager.default.fileExists(atPath: url.path) { try save(job, to: url) }
        }
        try save(set, to: local(set.id).appending(path: "layout.json"))
        try save(pending.binding, to: local(set.id).appending(path: "set.json"))
        bindings[set.id] = pending.binding
        sets[set.id] = set
        if let old = pending.replacing {
            guard old.volumeID.caseInsensitiveCompare(pending.binding.volumeID) == .orderedSame,
                  old.set != set.id else { throw BackupError.message("重新设置的任务与硬盘不匹配") }
            if let id = old.set {
                if let binding = bindings[id] {
                    guard binding.volumeID.caseInsensitiveCompare(old.volumeID) == .orderedSame,
                          binding.jobs.contains(old.job) else { throw BackupError.message("原任务已改变") }
                    let active = local(id).appending(path: "set.json")
                    if FileManager.default.fileExists(atPath: active.path) {
                        try FileManager.default.moveItem(at: active, to: local(id).appending(path: "retired-set.json"))
                    }
                    for job in binding.jobs {
                        automatic[job] = nil
                        if let engine = engines.removeValue(forKey: job) {
                            observers.removeValue(forKey: ObjectIdentifier(engine))?.cancel()
                            await engine.finishAndClose()
                        }
                    }
                    bindings[id] = nil; sets[id] = nil; stores[id] = nil
                }
            } else {
                automatic[old.job] = nil
                try await legacy.retireStandalone(old.job, volumeID: old.volumeID)
            }
            diskProgress[old.volumeID.uppercased()] = nil
        }
        if FileManager.default.fileExists(atPath: pendingURL(set.id).path) {
            try FileManager.default.removeItem(at: pendingURL(set.id))
        }
    }

    private func loadEngines(_ binding: Binding) async {
        for job in binding.jobs where engines[job] == nil {
            let engine = SyncEngine(storage: jobsDirectory(binding.id, job), allowInternal: allowInternal,
                                    monitor: monitor, queue: queue, host: host,
                                    automaticHandler: { [weak self] verify in Task { await self?.enqueue(job, verify: verify) } })
            engines[job] = engine
            observe(engine)
            await engine.setMediumOverrides(media)
            try? await engine.start(connect: false)
        }
    }

    public func volumesDidChange(mounted: URL? = nil, unmounted: URL? = nil) async {
        guard started, !closing else { return }
        if let mounted {
            for (disk, path) in ejectedVolumes where path.standardizedFileURL.path == mounted.standardizedFileURL.path {
                ejectedVolumes[disk] = nil
            }
        }
        if let unmounted {
            for (disk, connection) in connections where connection.mount.standardizedFileURL.path == unmounted.standardizedFileURL.path {
                disconnect(disk)
                disconnectedDisks.insert(disk)
            }
        }
        refreshRequested = true
        if mounted != nil || unmounted != nil || busy {
            publish()
            scheduleDiskRefresh()
            return
        }
        await checkConnectedDisks()
    }

    private func scheduleDiskRefresh() {
        guard diskRefreshTask == nil, !busy, !closing else { return }
        diskRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { await self?.checkConnectedDisks() }
        }
    }

    private func checkConnectedDisks() async {
        diskRefreshTask?.cancel()
        diskRefreshTask = nil
        guard !busy, !closing else { return }
        refreshRequested = false
        busy = true
        defer { endOperation() }
        await refreshDisks()
    }

    private func refreshDisks() async {
        let removed = disconnectedDisks
        disconnectedDisks.removeAll()
        for disk in removed {
            for (id, binding) in bindings where binding.volumeID.uppercased() == disk { stores[id] = nil }
            for folder in onDisk(disk) { await engine(for: folder.id)?.refreshConnection(available: false) }
        }
        await refreshLegacyConnection()
        await reconnect()
    }

    private func refreshLegacyConnection() async {
        if let job = legacy.presentation.job {
            let disk = job.volumeID.uppercased()
            if let mount = VolumeInfo.matchingMounts(job.volumeID, format: job.format).first {
                let isNew = connections[disk] == nil || legacy.presentation.volume == nil
                if !job.restoreOnly { considerConnection(disk, mount: mount) }
                if ejectedVolumes[disk] == nil, job.restoreOnly || connections[disk]?.decision == .allowed {
                    await legacy.refreshConnection()
                    if !job.restoreOnly && isNew { enqueue(job.id, verify: false) }
                } else if ejectedVolumes[disk] == nil {
                    await legacy.probeStandaloneRegistration()
                }
            } else {
                ejectedVolumes[disk] = nil
                disconnect(disk)
                await legacy.refreshConnection(available: false)
            }
        }
    }

    private func resolve(_ binding: Binding, mounts: [URL]) throws -> (Scope, VolumeInfo) {
        let access = Scope.resolving(binding.bookmark, fallback: binding.mount)
        var failure: (any Error)?
        for path in mounts {
            do {
                let info = try VolumeInfo.inspect(path)
                if info.identifier.caseInsensitiveCompare(binding.volumeID) == .orderedSame { return (access, info) }
            } catch { failure = error }
        }
        throw failure ?? BackupError.disconnected
    }

    private static let missingSet = BackupError.targetUnavailable("已认出这块硬盘，但找不到 BackupGenius 主目录的配置文件。可以通过新手引导重新设置备份。")

    private func reconnect() async {
        for binding in Array(bindings.values) {
            guard bindings[binding.id] != nil else { continue }
            let id = binding.id, volumeID = binding.volumeID.uppercased()
            let mounts = VolumeInfo.matchingMounts(binding.volumeID, format: sets[id]?.format)
            guard let mount = mounts.first else {
                stores[id] = nil
                ejectedVolumes[volumeID] = nil
                disconnect(volumeID)
                for job in binding.jobs { await engines[job]?.refreshConnection(available: false) }
                continue
            }
            guard ejectedVolumes[volumeID] == nil else { continue }
            let writable = binding.jobs.contains { job in
                engines[job]?.presentation.job?.restoreOnly == false && sets[id]?.mappings.first(where: { $0.job == job })?.enabled != false
            }
            if writable {
                considerConnection(volumeID, mount: mount)
                if connections[volumeID]?.decision != .allowed {
                    do {
                        let (access, volume) = try resolve(binding, mounts: mounts)
                        let absent = try withExtendedLifetime(access) {
                            let disk = try Tree(volume.mount.resolvingSymlinksInPath())
                            return try disk.entry(BackupSetStore.marker) == nil && disk.entry(BackupSetStore.pending) == nil
                        }
                        for job in binding.jobs {
                            if absent {
                                await engines[job]?.report(Self.missingSet)
                            } else if engines[job]?.presentation.progress.needsTargetSelection == true {
                                await engines[job]?.refreshConnection(available: false)
                            }
                        }
                    } catch {
                        for job in binding.jobs { await engines[job]?.report(error) }
                    }
                    continue
                }
            }
            if let old = stores[id], (try? old.disk.checkRoot()) == nil { stores[id] = nil }
            do {
                let (access, volume) = try resolve(binding, mounts: mounts)
                let alreadyOpen = stores[id] != nil
                let store = try stores[id] ?? BackupSetStore(access, volume: volume, interrupt: interrupt)
                store.volume = volume
                guard let set = try store.recover() else {
                    if try loadPending(id) != nil, !FileManager.default.fileExists(atPath: local(id).appending(path: "set.json").path) {
                        try FileManager.default.removeItem(at: pendingURL(id))
                        bindings[id] = nil
                        continue
                    }
                    throw Self.missingSet
                }
                guard set.id == id else { throw BackupError.message("这块硬盘上的配置属于另一份备份，请打开已有备份。") }
                if let pending = try loadPending(id) {
                    if set.revision >= pending.revision { try await finalize(pending, set: set) }
                    else { try FileManager.default.removeItem(at: pendingURL(id)) }
                }
                stores[id] = store
                try await attach(set, to: store)
                if !alreadyOpen { for job in set.mappings where job.enabled { enqueue(job.job, verify: false) } }
            } catch {
                stores[id] = nil
                for job in binding.jobs {
                    try? await engines[job]?.bindMember(to: nil, relative: nil)
                    await engines[job]?.report(error)
                }
            }
        }
    }

    private func attach(_ set: BackupSet, to store: BackupSetStore) async throws {
        guard var binding = bindings[set.id] else { return }
        let missing = set.mappings.filter { !binding.jobs.contains($0.job) }
        if !missing.isEmpty || binding.mount.path != store.volume.mount.path || sets[set.id] != set {
            binding.mount = store.volume.mount
            binding.jobs.append(contentsOf: missing.map(\.job))
            let jobs = missing.map { makeJob($0, in: set, binding: binding, volume: store.volume, source: nil, automatic: false, eject: false) }
            try await finalize(PendingSetup(binding: binding, revision: set.revision, jobs: jobs), set: set)
        }
        await loadEngines(binding)
        for mapping in set.mappings {
            try? await engines[mapping.job]?.bindMember(to: store.volume, relative: BackupSet.target(mapping.folder))
        }
        publish()
    }

    public func previewSetup(volumeRoot: URL, sources: [URL], replacing jobID: UUID? = nil) throws -> BackupSetupPreview {
        let access = Scope(volumeRoot)
        let volume = try VolumeInfo.inspect(access.url)
        try validateDisk(access, volume: volume)
        let disk = try Tree(volume.mount.resolvingSymlinksInPath())
        let existing = try BackupSetStore.read(disk, volume: volume)
        let replacing: Replacement? = try jobID.map { id in
            guard let status = engine(for: id)?.presentation, let job = status.job, !job.restoreOnly,
                  status.progress.needsTargetSelection == true,
                  job.volumeID.caseInsensitiveCompare(volume.identifier) == .orderedSame else {
                throw BackupError.message("请选择原先登记的备份硬盘，或重新检查当前任务。")
            }
            let old = Replacement(job: id, set: job.setID, volumeID: volume.identifier)
            try validateReplacement(old, disk: disk, existing: existing)
            return old
        }
        if replacing == nil, folderStatuses.contains(where: {
            $0.job.volumeID.caseInsensitiveCompare(volume.identifier) == .orderedSame &&
            !$0.job.restoreOnly && $0.snapshot.progress.needsTargetSelection == true
        }) {
            throw BackupError.message("这块盘的原配置缺失。请从其备份主页选择「将此硬盘重新设为备份盘」。")
        }
        var rows = (existing?.mappings ?? []).map { mapping in
            BackupSetupRow(id: mapping.id, source: engines[mapping.job]?.presentation.job?.source,
                           name: mapping.name, group: mapping.group, previousFolder: mapping.folder)
        }
        guard !sources.isEmpty else { throw BackupError.message("请选择至少一个源文件夹") }
        var selected: [UUID: (Scope, String)] = [:]
        var paths = rows.compactMap(\.source).filter { !overlaps($0, volume.mount.appending(path: BackupSet.folderName)) }
        let target = volume.mount.appending(path: BackupSet.folderName)
        for source in sources {
            let scope = Scope(source)
            let tree = try Tree(scope.url.resolvingSymlinksInPath())
            let url = tree.url
            guard !paths.contains(where: { overlaps($0, url) }) else {
                throw BackupError.message("已选文件夹包含重复或父子目录：\(url.path)")
            }
            guard !overlaps(url, target), !overlaps(url, root.resolvingSymlinksInPath()),
                  !overlaps(url, volume.mount.appending(path: storageName)) else {
                throw BackupError.message("源文件夹与备份位置重叠：\(url.path)")
            }
            let id = UUID()
            let name = url.lastPathComponent
            rows.append(BackupSetupRow(id: id, source: url, name: name, group: "", previousFolder: nil))
            paths.append(url)
            selected[id] = (scope, try SyncEngine.identity(tree))
        }
        let key: (String) -> String = { pathKey($0, caseSensitive: volume.caseSensitive) }
        let counts = Dictionary(grouping: rows, by: { key($0.name) }).mapValues(\.count)
        let direct = Set(rows.filter { $0.group.isEmpty && counts[key($0.name)] == 1 }.map { key($0.name) })
        var used = Set(rows.filter { !$0.group.isEmpty }.map { key($0.folder) })
        for index in rows.indices where rows[index].group.isEmpty && counts[key(rows[index].name), default: 0] > 1 {
            let row = rows[index]
            let parent = row.source?.deletingLastPathComponent().lastPathComponent ?? ""
            let base = parent.isEmpty || parent == "/" || isBackupControl(parent) ? "来源" : parent
            var group = base
            var suffix = 2
            while direct.contains(key(group)) || used.contains(key(pathJoin(group, row.name))) {
                group = "\(base) \(suffix)"
                suffix += 1
            }
            rows[index].group = group
            used.insert(key(rows[index].folder))
        }
        if replacing != nil {
            let reserved = Set(rows.map { key($0.name) })
            for i in rows.indices where try disk.entry(BackupSet.target(rows[i].folder)) != nil {
                var group = "新备份"
                var suffix = 2
                while try disk.entry(BackupSet.target(group)) != nil || reserved.contains(key(group)) ||
                    rows.contains(where: { key($0.folder) == key(pathJoin(group, rows[i].name)) }) {
                    group = "新备份 \(suffix)"
                    suffix += 1
                }
                rows[i].group = group
            }
        }
        let preview = BackupSetupPreview(id: UUID(), volume: volume, rows: rows)
        draft = Draft(replacing: replacing, preview: preview, access: access, current: existing, sources: selected)
        return preview
    }

    private func validateReplacement(_ old: Replacement, disk: Tree, existing: BackupSet?) throws {
        guard existing == nil, try disk.entry(BackupSetStore.pending) == nil else {
            throw BackupError.message("硬盘上已有备份配置或待恢复的操作，请先打开已有备份。")
        }
        guard let job = engine(for: old.job)?.presentation.job, job.setID == old.set,
              job.volumeID.caseInsensitiveCompare(old.volumeID) == .orderedSame else {
            throw BackupError.message("原任务已改变，请重新打开新手引导。")
        }
        if job.setID == nil {
            let path = job.targetRelativePath
            if try disk.entry(pathJoin(path, identityName)) != nil {
                let folder = path.isEmpty ? disk : try disk.subtree(path)
                let volume = try VolumeInfo.inspect(disk.url)
                guard try Repository.jobID(folder, volume: volume) == old.job,
                      try disk.entry("\(storageName)/\(old.job.uuidString)/job.json") == nil else {
                    throw BackupError.message("原位置仍有备份配置，请先验证原备份位置。")
                }
            }
            guard try disk.entry(pathJoin(path, "\(controlName)/job.json")) == nil else {
                throw BackupError.message("原位置仍有备份配置，请先验证原备份位置。")
            }
        }
    }

    private func overlaps(_ lhs: URL, _ rhs: URL) -> Bool {
        relativePath(lhs, in: rhs) != nil || relativePath(rhs, in: lhs) != nil
    }

    private func validateDisk(_ access: Scope, volume: VolumeInfo) throws {
        guard allowInternal || volume.isExternal else { throw BackupError.message("请选择外置备份硬盘") }
        guard access.url.resolvingSymlinksInPath().path == volume.mount.resolvingSymlinksInPath().path,
              !volume.identifier.isEmpty else { throw BackupError.message("请选择备份硬盘的根目录") }
    }

    private func bookmark(_ scope: Scope, readOnly: Bool) throws -> Data? {
        if allowInternal { return try scope.url.bookmarkData(options: .minimalBookmark) }
        let options: URL.BookmarkCreationOptions = readOnly ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : .withSecurityScope
        return try scope.url.bookmarkData(options: options)
    }

    public func discardSetup(_ id: UUID) {
        if draft?.preview.id == id { draft = nil }
    }

    @discardableResult
    public func confirmSetup(_ id: UUID, groups: [UUID: String] = [:], automatic: Bool = true,
                             ejectAfterBackup: Bool = true) async throws -> BackupSet {
        try beginOperation()
        defer { endOperation() }
        guard let draft, draft.preview.id == id else { throw BackupError.message("请重新预览备份映射") }
        let volume = try VolumeInfo.inspect(draft.access.url)
        try validateDisk(draft.access, volume: volume)
        guard volume.identifier == draft.preview.volume.identifier else { throw BackupError.message("备份硬盘已更换") }
        var set = draft.current ?? BackupSet(format: volume.format)
        let old = set
        let store = try stores[set.id] ?? BackupSetStore(draft.access, volume: volume, interrupt: interrupt)
        if let old = draft.replacing {
            if old.set == nil { try await legacy.confirmStandaloneMissing(old.job) }
            try validateReplacement(old, disk: store.disk, existing: store.read())
        } else {
            guard try store.recover() == draft.current else { throw BackupError.message("备份映射已改变，请重新预览") }
        }
        var binding = try bindings[set.id] ?? Binding(id: set.id, volumeID: volume.identifier, mount: volume.mount,
                                                    bookmark: bookmark(draft.access, readOnly: false), jobs: [])
        var additions: [Marker] = []
        var moves: [SetMove] = []
        var jobs: [BackupJob] = []
        guard set.revision < Int64.max else { throw BackupError.message("备份集合的代次已满") }
        set.revision += 1
        set.mappings = []
        for row in draft.preview.rows {
            let group = groups[row.id] ?? row.group
            guard group.isEmpty || (try? pathComponents(group).count) == 1,
                  row.group.isEmpty || !group.isEmpty else { throw BackupError.message("请输入有效的来源分组名称") }
            let folder = pathJoin(group, row.name)
            if var mapping = old.mappings.first(where: { $0.id == row.id }) {
                if mapping.folder != folder {
                    try ensureMemberWriter(mapping.job, store: store)
                    moves.append(SetMove(from: mapping.folder, to: folder, job: mapping.job))
                    mapping.folder = folder
                }
                set.mappings.append(mapping)
            } else if let (scope, identity) = draft.sources[row.id], let url = row.source {
                let tree = try Tree(url)
                guard try SyncEngine.identity(tree) == identity else { throw BackupError.message("源文件夹已移动，请重新选择") }
                if draft.replacing != nil, try store.disk.entry(BackupSet.target(folder)) != nil {
                    throw BackupError.message("新的备份位置已被占用，请返回上一步重新预览。")
                }
                let mapping = FolderMapping(id: row.id, job: UUID(), folder: folder, enabled: true)
                set.mappings.append(mapping)
                let source = (url, try bookmark(scope, readOnly: true), identity)
                var job = makeJob(mapping, in: set, binding: binding, volume: volume, source: source,
                                  automatic: automatic, eject: ejectAfterBackup)
                // A foreign file can appear even after the user confirmed a vacant destination.
                if draft.replacing != nil { job.existingFiles = .preserve }
                additions.append(volume.format == .exfat ?
                    Marker(version: 2, job: job.id, format: .exfat, initialWriter: host, legacyGeneration: 0) :
                    Marker(version: 1, job: job.id, volume: volume.identifier, format: .apfs))
                jobs.append(job)
                binding.jobs.append(job.id)
            }
        }
        try set.validate(on: volume)
        let pending = PendingSetup(replacing: draft.replacing, binding: binding, revision: set.revision, jobs: jobs)
        try save(pending, to: pendingURL(set.id))
        for move in moves { try await engines[move.job]?.bindMember(to: nil, relative: nil) }
        do {
            try store.apply(SetTransition(base: old.revision, next: set, additions: additions, moves: moves))
            try await finalize(pending, set: set)
        } catch {
            bindings[set.id] = bindings[set.id] ?? binding
            stores[set.id] = store
            refreshRequested = true
            throw error
        }
        stores[set.id] = store
        self.draft = nil
        try await attach(set, to: store)
        paused = false
        connections[volume.identifier.uppercased()] = Connection(mount: volume.mount, decision: .allowed)
        for job in jobs where job.automatic { enqueue(job.id, verify: false) }
        return set
    }

    private func ensureMemberWriter(_ job: UUID, store: BackupSetStore) throws {
        guard let status = engines[job]?.presentation, status.job?.restoreOnly == false,
              status.progress.state != .takeoverRequired, status.volume != nil else {
            throw BackupError.message("请先在本机接管需要调整位置的备份文件夹")
        }
    }

    private func makeJob(_ mapping: FolderMapping, in set: BackupSet, binding: Binding, volume: VolumeInfo,
                         source: (URL, Data?, String)?, automatic: Bool, eject: Bool) -> BackupJob {
        let relative = BackupSet.target(mapping.folder)
        let target = volume.mount.appending(path: relative, directoryHint: .isDirectory)
        return BackupJob(id: mapping.job, source: source?.0 ?? target, target: target, volumeID: binding.volumeID,
                         volumeName: volume.name, format: volume.format, sourceBookmark: source?.1,
                         targetBookmark: nil, sourceIdentity: source?.2 ?? "", targetRelativePath: relative,
                         automatic: automatic, restoreOnly: source == nil, existingFiles: .updateFromSource,
                         ejectAfterBackup: eject, storageBookmark: binding.bookmark, setID: set.id)
    }

    public func openCollection(on volumeRoot: URL) async throws {
        try beginOperation()
        defer { endOperation() }
        let access = Scope(volumeRoot)
        let volume = try VolumeInfo.inspect(access.url)
        try validateDisk(access, volume: volume)
        let disk = try Tree(volume.mount.resolvingSymlinksInPath())
        let existing = try BackupSetStore.read(disk, volume: volume)
        let store = try existing.flatMap { stores[$0.id] } ?? BackupSetStore(access, volume: volume, interrupt: interrupt)
        guard let set = try store.recover() else { throw BackupError.message("这块硬盘没有 BackupGenius 备份集合") }
        if bindings[set.id] == nil {
            let binding = Binding(id: set.id, volumeID: volume.identifier, mount: volume.mount,
                                  bookmark: try bookmark(access, readOnly: false), jobs: set.mappings.map(\.job))
            let jobs = set.mappings.map { makeJob($0, in: set, binding: binding, volume: volume, source: nil, automatic: false, eject: false) }
            try await finalize(PendingSetup(binding: binding, revision: set.revision, jobs: jobs), set: set)
        }
        stores[set.id] = store
        try await attach(set, to: store)
    }

    public func setEnabled(_ enabled: Bool, job id: UUID) async throws {
        try beginOperation()
        defer { endOperation() }
        guard let setID = engines[id]?.presentation.job?.setID, var set = sets[setID], let store = stores[setID],
              let index = set.mappings.firstIndex(where: { $0.job == id }) else { throw BackupError.disconnected }
        try ensureMemberWriter(id, store: store)
        let base = set.revision
        guard base < Int64.max else { throw BackupError.message("备份集合的代次已满") }
        set.revision += 1
        set.mappings[index].enabled = enabled
        try store.apply(SetTransition(base: base, next: set, additions: [], moves: []))
        try await attach(set, to: store)
        if enabled { enqueue(id, verify: false) }
    }

    public func setMedium(_ medium: StorageMedium?, device: StorageDeviceInfo) async throws {
        guard !device.identifier.isEmpty else { return }
        media[device.identifier.uppercased()] = medium
        try save(media, to: mediaURL)
        for engine in allEngines { await engine.setMediumOverrides(media) }
        publish()
    }

    public func setAutomatic(_ enabled: Bool, job id: UUID) async throws {
        guard let engine = engine(for: id) else { return }
        try await engine.setAutomatic(enabled)
        if enabled { enqueue(id, verify: false) }
    }

    public func setAskOnConnect(_ value: Bool) throws {
        try save(value, to: askOnConnectURL)
        askOnConnect = value
        if !value {
            for (disk, connection) in connections {
                if case .waiting = connection.decision {
                    connections[disk]?.decision = .allowed
                    refreshRequested = true
                }
            }
        }
        if refreshRequested { scheduleDiskRefresh() }
        publish()
    }

    public func respondToBackupPrompt(_ id: UUID, backup: Bool) {
        guard !closing, let disk = connections.first(where: { $0.value.decision == .waiting(id) })?.key else { return }
        connections[disk]?.decision = backup ? .allowed : .later
        if backup { confirmed[disk] = confirmed[disk] ?? false }
        publish()
        scheduleAutomatic()
    }

    public func setEjectAfterBackup(_ enabled: Bool, job id: UUID) async throws {
        guard let selected = engine(for: id), let job = selected.presentation.job else { return }
        if let setID = job.setID, let set = sets[setID] {
            for mapping in set.mappings { try await engines[mapping.job]?.setEjectAfterBackup(enabled) }
        } else {
            try await selected.setEjectAfterBackup(enabled)
        }
    }

    public func restore(_ id: UUID, version: UUID?, point: UUID? = nil, to folder: URL) async throws -> URL {
        try beginOperation()
        defer { endOperation() }
        guard let engine = engine(for: id) else { throw BackupError.disconnected }
        if let job = engine.presentation.job, let connection = connections[job.volumeID.uppercased()],
           engine.presentation.volume == nil {
            try await openForRestore(job, engine: engine, at: connection.mount)
        }
        return try await engine.restore(version, point: point, to: folder)
    }

    public func diagnose(_ id: UUID, speed: Bool) async throws -> (DiskHealthReport, DiskSpeedReport?) {
        try beginOperation()
        defer { endOperation() }
        guard let engine = engine(for: id), let job = engine.presentation.job else { throw BackupError.disconnected }
        if let connection = connections[job.volumeID.uppercased()], engine.presentation.volume == nil {
            try await openForRestore(job, engine: engine, at: connection.mount)
        }
        guard let volume = engine.presentation.volume else { throw BackupError.disconnected }
        let target = volume.mount.appending(path: engine.presentation.job!.targetRelativePath)
        let health = try await DiskDiagnostics.health(at: target)
        let result = speed ? try await DiskDiagnostics.measure(at: target) : nil
        return (health, result)
    }

    private func openForRestore(_ job: BackupJob, engine: SyncEngine, at mount: URL) async throws {
        if let set = job.setID, let binding = bindings[set] {
            let (access, volume) = try resolve(binding, mounts: [mount])
            let store = try stores[set] ?? BackupSetStore(access, volume: volume, interrupt: interrupt)
            guard let layout = try store.recover(), layout.id == set else { throw BackupError.disconnected }
            stores[set] = store
            try await attach(layout, to: store)
        } else {
            await engine.refreshConnection()
        }
    }

    public func confirmTakeover(job id: UUID, preview: UUID, choices: [String: TakeoverChoice]) async throws -> BackupJob {
        try beginOperation()
        defer { endOperation() }
        guard let engine = engine(for: id) else { throw BackupError.disconnected }
        let job = try await engine.confirmTakeover(preview, choices: choices)
        if let volume = engine.presentation.volume {
            connections[job.volumeID.uppercased()] = Connection(mount: volume.mount, decision: .allowed)
        }
        enqueue(id, verify: false)
        return job
    }

    private func writableFolders(_ folders: [BackupFolderStatus], on disk: String) -> [BackupFolderStatus] {
        folders.filter {
            $0.job.volumeID.uppercased() == disk && !$0.job.restoreOnly && $0.mapping?.enabled != false
        }
    }

    private func considerConnection(_ disk: String, mount: URL) {
        guard ejectedVolumes[disk] == nil else { return }
        if connections[disk] != nil {
            connections[disk]?.mount = mount
        } else {
            let decision: ConnectionDecision = askOnConnect ? .waiting(UUID()) : .allowed
            connections[disk] = Connection(mount: mount, decision: decision)
        }
    }

    private func offerLegacyConnection() {
        guard !closing, let job = legacy.presentation.job, !job.restoreOnly, let volume = legacy.presentation.volume,
              connections[job.volumeID.uppercased()] == nil else { return }
        connections[job.volumeID.uppercased()] = Connection(mount: volume.mount, decision: .allowed)
        enqueue(job.id, verify: false)
    }

    private func disconnect(_ disk: String) {
        connections[disk] = nil
        confirmed[disk] = nil
        for folder in onDisk(disk) { automatic[folder.id] = nil }
    }

    private func enqueue(_ id: UUID?, verify: Bool) {
        guard let id = id ?? legacy.presentation.job?.id, !closing,
              let snapshot = engine(for: id)?.presentation, let job = snapshot.job,
              job.automatic, !job.restoreOnly, snapshot.volume != nil, snapshot.progress.state != .takeoverRequired,
              connections[job.volumeID.uppercased()]?.decision == .allowed else { return }
        if let setID = job.setID,
           sets[setID]?.mappings.first(where: { $0.job == id })?.enabled != true { return }
        automatic[id] = verify || automatic[id] == true
        scheduleAutomatic()
    }

    private func scheduleAutomatic() {
        guard (!automatic.isEmpty || !confirmed.isEmpty), automaticTask == nil,
              !busy, !refreshRequested, !paused, !closing else { return }
        automaticTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { await self?.runAutomatic() }
        }
    }

    private func runAutomatic() async {
        automaticTask = nil
        guard !busy, !refreshRequested, !paused, !closing else { return }
        if let (disk, verify) = confirmed.first {
            await runDisk(disk, verify: verify, requested: nil)
            return
        }
        guard let id = automatic.keys.first,
              let job = engine(for: id)?.presentation.job else { return }
        let device = job.volumeID.uppercased()
        let due = automatic.filter { engine(for: $0.key)?.presentation.job?.volumeID.uppercased() == device }
        for key in due.keys { automatic[key] = nil }
        await runDisk(device, verify: false, requested: due)
    }

    public func sync(_ id: UUID, verify: Bool = false) async {
        guard let job = engine(for: id)?.presentation.job, !closing, !paused else { return }
        let disk = job.volumeID.uppercased()
        if busy || refreshRequested {
            confirmed[disk] = verify || confirmed[disk] == true
            return
        }
        await runDisk(disk, verify: verify || confirmed[disk] == true, requested: nil)
    }

    public func repairTarget(_ id: UUID, folder: URL, volumeRoot: URL, startFresh: Bool) async throws -> BackupJob {
        try beginOperation()
        defer { endOperation() }
        let repaired = try await legacy.repairTarget(id, folder: folder, volumeRoot: volumeRoot, startFresh: startFresh)
        let disk = repaired.volumeID.uppercased()
        diskProgress[disk] = nil
        connections[disk] = Connection(mount: volumeRoot, decision: .allowed)
        if !repaired.restoreOnly && legacy.presentation.progress.state == .ready { confirmed[disk] = false }
        return repaired
    }

    private func onDisk(_ id: String) -> [BackupFolderStatus] {
        folderStatuses.filter { $0.job.volumeID.uppercased() == id }.sorted { ($0.title, $0.id.uuidString) < ($1.title, $1.id.uuidString) }
    }

    private func runDisk(_ diskID: String, verify: Bool, requested: [UUID: Bool]?) async {
        guard !busy, !paused, !closing, !refreshRequested else { return }
        busy = true
        defer { endOperation() }
        if requested == nil, connections[diskID] != nil {
            confirmed[diskID] = verify || confirmed[diskID] == true
            connections[diskID]?.decision = .allowed
            if writableFolders(folderStatuses, on: diskID).contains(where: { $0.snapshot.volume == nil }) {
                await refreshDisks()
            }
            guard !paused, !closing, !refreshRequested else { return }
        }
        if stores.contains(where: { id, store in
            bindings[id]?.volumeID.uppercased() == diskID && (try? store.read()) != sets[id]
        }) { await reconnect() }
        confirmed[diskID] = nil
        let all = onDisk(diskID).filter { !$0.job.restoreOnly && $0.mapping?.enabled != false }
        let eligible = all.filter { requested == nil || $0.job.automatic }
        if let volume = eligible.compactMap(\.snapshot.volume).first {
            connections[diskID] = Connection(mount: volume.mount, decision: .allowed)
        } else if connections[diskID] == nil { return }
        for folder in eligible { automatic[folder.id] = nil }
        var summary = SyncProgress(state: .checking)
        var success = true
        var ejectionRequested = false
        let begin = Date()
        // Later folders have not been scanned. Use their own completed runs; never treat missing history as zero.
        var suffix: Double? = 0
        var tails: [UUID: Double] = [:]
        for folder in eligible.reversed() {
            tails[folder.id] = suffix
            if folder.id != eligible.first?.id, let known = suffix {
                suffix = await folder.engine.typicalRunDuration().map { known + $0 }
            }
        }
        defer { followingSeconds = nil }
        for folder in eligible {
            if paused || closing { break }
            guard let engine = engine(for: folder.id) else { continue }
            followingSeconds = tails[folder.id]
            running = folder.id
            diskProgress[diskID] = summary
            publish()
            do {
                let result: SyncProgress
                if engine.presentation.volume == nil, engine.presentation.progress.state == .needsAttention {
                    result = engine.presentation.progress
                } else {
                    try await alignFolderName(folder, engine: engine)
                    result = try await (verify || requested?[folder.id] == true ? engine.verify() : engine.syncNow())
                }
                summary.add(result)
                success = success && result.state == .upToDate
                if result.state != .upToDate, summary.message == nil { summary.message = result.message ?? "有备份文件夹需要处理" }
                ejectionRequested = ejectionRequested || folder.job.ejectAfterBackup == true
            } catch {
                success = false
                summary.message = error.localizedDescription
                summary.issueCount += 1
                await engine.report(error)
            }
        }
        running = nil
        summary.state = paused ? .paused : (success ? .upToDate : .needsAttention)
        summary.elapsedSeconds = Date().timeIntervalSince(begin)
        summary.lastSuccess = success && !paused ? Date() : diskProgress[diskID]?.lastSuccess
        diskProgress[diskID] = summary
        if success && !paused && ejectionRequested && eligible.count == all.count {
            do {
                var pending = false
                for folder in eligible {
                    if try await engine(for: folder.id)?.hasPendingChanges() == true {
                        if folder.job.automatic { automatic[folder.id] = false }
                        pending = true
                    }
                }
                if !pending && !automatic.keys.contains(where: { key in eligible.contains(where: { $0.id == key }) }) {
                    try await ejectDisk(diskID)
                }
            } catch {
                diskProgress[diskID]?.message = "备份已完成。\(error.localizedDescription)"
            }
        }
    }

    private func alignFolderName(_ status: BackupFolderStatus, engine: SyncEngine) async throws {
        guard let id = status.job.setID, let store = stores[id], var set = sets[id],
              let index = set.mappings.firstIndex(where: { $0.job == status.id }),
              engine.presentation.progress.state != .takeoverRequired else { return }
        let source = try await engine.memberSource()
        let mapping = set.mappings[index]
        let folder = pathJoin(mapping.group, source.lastPathComponent)
        if folder == mapping.folder {
            if source != status.job.source { try await engine.bindMember(to: store.volume, relative: nil, source: source) }
            return
        }
        let base = set.revision
        guard base < Int64.max else { throw BackupError.message("备份集合的代次已满") }
        set.revision += 1
        set.mappings[index].folder = folder
        try set.validate(on: store.volume)
        try await engine.bindMember(to: nil, relative: nil)
        do {
            try store.apply(SetTransition(base: base, next: set, additions: [],
                                          moves: [SetMove(from: mapping.folder, to: folder, job: mapping.job)]))
            try await attach(set, to: store)
            try await engine.bindMember(to: store.volume, relative: BackupSet.target(folder), source: source)
        } catch {
            refreshRequested = true
            throw error
        }
    }

    public func pause() {
        paused = true
        for engine in allEngines { engine.pause() }
        publish()
    }

    public func resume(_ id: UUID) async {
        paused = false
        for engine in allEngines { engine.resume() }
        if !busy, let job = engine(for: id)?.presentation.job,
           connections[job.volumeID.uppercased()]?.decision == .allowed { await sync(id) }
        scheduleAutomatic()
    }

    public func eject(_ id: UUID) async throws {
        guard let job = engine(for: id)?.presentation.job else { throw BackupError.disconnected }
        if busy {
            pause()
            await withCheckedContinuation { waiters.append($0) }
        }
        try beginOperation()
        defer { endOperation() }
        try await ejectDisk(job.volumeID.uppercased())
        paused = false
    }

    private func ejectDisk(_ id: String) async throws {
        let members = onDisk(id)
        guard let mount = members.compactMap(\.snapshot.volume).first?.mount ?? connections[id]?.mount,
              VolumeInfo.matchingMounts(id).contains(where: { $0.standardizedFileURL.path == mount.standardizedFileURL.path })
        else { throw BackupError.disconnected }
        let eject = try prepareEjection(mount)
        let setIDs = Set(members.compactMap(\.job.setID))
        var released: [SyncEngine] = []
        do {
            for member in members {
                if let engine = engine(for: member.id) {
                    try await engine.releaseForEjection()
                    released.append(engine)
                }
            }
            for set in setIDs { stores[set] = nil }
            try await eject()
            ejectedVolumes[id] = mount
            disconnect(id)
            diskProgress[id]?.state = .ejected
            for engine in released { await engine.didEject(nil) }
        } catch {
            for engine in released { await engine.didEject(error.localizedDescription) }
            refreshRequested = true
            throw error
        }
    }

    public func finishAndClose() async {
        closing = true
        automaticTask?.cancel()
        progressTask?.cancel()
        diskRefreshTask?.cancel()
        pause()
        if busy { await withCheckedContinuation { waiters.append($0) } }
        for engine in allEngines { await engine.finishAndClose() }
        stores.removeAll()
        for observer in observers.values { observer.cancel() }
    }
}

private extension SyncProgress {
    mutating func add(_ result: SyncProgress) {
        examined += result.examined
        planned += result.planned
        processed += result.processed
        skipped += result.skipped
        trackedFiles += result.trackedFiles
        unmanaged += result.unmanaged
        issueCount += result.issueCount
        sourceReadBytes += result.sourceReadBytes
        targetReadBytes += result.targetReadBytes
        latestWrittenBytes += result.latestWrittenBytes
        historyWrittenBytes += result.historyWrittenBytes
        sourceReadRequests += result.sourceReadRequests
        targetReadRequests += result.targetReadRequests
        latestWriteRequests += result.latestWriteRequests
        ioBufferBudget = max(ioBufferBudget, result.ioBufferBudget)
    }
}
