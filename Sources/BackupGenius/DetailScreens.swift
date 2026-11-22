import SwiftUI
import AppKit
import ServiceManagement
import BackupCore

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let mode: SetupMode
    @ViewState private var source: URL?
    @ViewState private var target: URL?
    @ViewState private var volume: VolumeInfo?
    @ViewState private var organizedTarget = false
    @ViewState private var setTarget = false
    @ViewState private var automatic = true
    @ViewState private var ejectAfterBackup = false
    @ViewState private var existingFiles = ExistingFilesPolicy.preserve
    @ViewState private var login = false
    @ViewState private var pending = false
    @ViewState private var checkingDisk = false
    @ViewState private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(symbol: mode == .configure ? "externaldrive.badge.plus" : "archivebox",
                        title: mode == .configure ? "设置备份" : "打开已有备份",
                        subtitle: mode == .configure ? "选择源文件夹与硬盘上的备份位置。"
                                                     : "打开硬盘上的 BackupGenius 主目录，继续浏览和恢复。")
            Form {
                Section("文件夹") {
                    if mode == .configure {
                        folderRow("源文件夹", url: source) {
                            Task {
                                if let url = await chooseFolder(title: "选择源文件夹", prompt: "选择") {
                                    source = url
                                    failure = nil
                                }
                            }
                        }
                    }
                    folderRow("硬盘上的目标文件夹", url: target) {
                        Task {
                            if let url = await chooseFolder(title: "选择外置硬盘上的文件夹", prompt: "选择", canCreate: true) {
                                await inspect(url)
                            }
                        }
                    }
                    if checkingDisk {
                        ProgressView("正在检查硬盘…").controlSize(.small)
                    }
                    if let volume {
                        LabeledContent("硬盘") {
                            Text("\(volume.name) · \(volume.format.name) · 可用 \(byteCount(volume.availableBytes))")
                        }
                    }
                }
                if mode == .configure {
                    Section("规则") {
                        LabeledContent("同步方向", value: "Mac → 外置硬盘")
                        LabeledContent("旧版保留", value: "\(BackupJob.retentionDays) 天")
                        Toggle("允许自动同步", isOn: $automatic)
                        Toggle("备份完成后自动推出硬盘", isOn: $ejectAfterBackup)
                        ExistingFilesOptions(policy: $existingFiles)
                        Toggle("登录时启动", isOn: $login)
                    }
                    if volume?.format == .exfat {
                        Label("exFAT 备份可在 Mac 与 Windows 间接管。切换电脑时请先预览并对齐源文件夹。",
                              systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)

            SheetActions(pending: pending, cancelTitle: "取消") {
                CapsuleButton(title: mode == .configure ? "保存任务" : "打开",
                              systemImage: mode == .configure ? "checkmark" : "arrow.right",
                              action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(target == nil || volume == nil || (mode == .configure && source == nil) || pending || checkingDisk)
                    .frame(maxWidth: 260)
            }
        }
        .frame(width: 580, height: mode == .configure ? 620 : 400)
        .background(CardWindowBackground())
        .interactiveDismissDisabled(pending)
        .onAppear {
            if mode == .configure {
                source = model.job?.restoreOnly == false ? model.job?.source : nil
                existingFiles = model.job?.existingFilesPolicy ?? .preserve
                ejectAfterBackup = model.job?.ejectAfterBackup == true
                if let job = model.job, model.volume != nil {
                    target = job.target
                    volume = model.volume
                    organizedTarget = model.organizedStorage
                    automatic = job.restoreOnly || job.automatic
                }
                login = model.loginEnabled
            }
        }
    }

    private func folderRow(_ title: String, url: URL?, choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.medium))
            HStack(spacing: 10) {
                if let url {
                    Text(url.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).help(url.path)
                } else {
                    Text("未选择").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(url == nil ? "选择…" : "更改…", action: choose)
                    .accessibilityLabel("选择\(title)")
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(pending)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func inspect(_ url: URL) async {
        checkingDisk = true
        defer { checkingDisk = false }
        target = url
        volume = nil
        organizedTarget = false
        setTarget = false
        failure = nil
        do {
            let result = try await Task.detached(priority: .utility) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let marker = url.appending(path: ".backup-genius.json")
                let hasMarker = FileManager.default.fileExists(atPath: marker.path)
                let set = hasMarker && (try? JSONDecoder().decode(BackupSet.self, from: Data(contentsOf: marker)).layout) == 2
                return (try VolumeInfo.inspect(url), hasMarker, set)
            }.value
            guard result.0.isExternal else { throw BackupError.message("请选择外置硬盘上的文件夹") }
            if mode == .configure && url.resolvingSymlinksInPath().path == result.0.mount.resolvingSymlinksInPath().path {
                throw BackupError.message("请在硬盘内选择一个文件夹，备份记录会放在这个文件夹之外")
            }
            volume = result.0
            organizedTarget = result.1
            setTarget = result.2
        } catch {
            failure = error.localizedDescription
        }
    }

    private func save() {
        guard let target, let volume else { return }
        let engine = model.engine
        pending = true
        failure = nil
        Task {
            defer { pending = false }
            do {
                let alreadyAuthorized = mode == .configure && model.organizedStorage && model.job?.target.path == target.path
                var disk: URL?
                if (mode == .configure && !alreadyAuthorized) || (mode == .existing && organizedTarget) {
                    guard let selected = await chooseFolder(title: "选择备份硬盘的根目录以存放记录", prompt: "授权",
                                                           startingAt: volume.mount) else { return }
                    disk = selected
                }
                switch mode {
                case .configure:
                    guard let source else { return }
                    let job = try await engine.configure(source: source, target: target, automatic: automatic,
                                                         existingFiles: existingFiles, ejectAfterBackup: ejectAfterBackup,
                                                         volumeRoot: disk)
                    await model.updateSelection(model.coordinator.presentation, selecting: job.id)
                    if login != model.loginEnabled { model.setLogin(login) }
                    model.page = .overview
                case .existing:
                    if setTarget, let disk {
                        try await model.coordinator.openCollection(on: disk)
                        let snapshot = await model.coordinator.presentation
                        let id = snapshot.folders.first { $0.job.setID != nil && $0.job.volumeID.caseInsensitiveCompare(volume.identifier) == .orderedSame }?.id
                        model.updateSelection(snapshot, selecting: id)
                    } else {
                        let job = try await model.coordinator.legacy.openExisting(target: target, volumeRoot: disk)
                        await model.updateSelection(model.coordinator.presentation, selecting: job.id)
                    }
                    model.page = .history
                    model.loadRecords()
                case .takeover, .guide, .restartGuide:
                    return
                }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// 弹窗统一的配对卡片式头部：小产品图 + 居中标题 + 说明。
struct SheetHeader: View {
    let symbol: String
    let title: String
    var subtitle: String?
    var tint: Color = .accentColor

    var body: some View {
        VStack(spacing: 12) {
            HeroArtwork(symbol: symbol, tint: tint, size: 68)
            Text(title)
                .roundedTitle()
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }
        }
        .padding(.top, 24)
        .padding(.bottom, 16)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }
}

/// 弹窗底部：胶囊主按钮居中，取消为纯文字次要按钮。
struct SheetActions<Actions: View>: View {
    var pending = false
    var cancelTitle = "取消"
    @ViewBuilder var actions: Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            if pending {
                ProgressView().controlSize(.small)
            }
            actions
                .frame(maxWidth: .infinity)
            TextActionButton(title: cancelTitle, tint: .secondary) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(pending)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
    }
}

private struct ExistingFilesOptions: View {
    @Binding var policy: ExistingFilesPolicy

    var body: some View {
        Picker("目标中已有同名文件", selection: $policy) {
            Text("保留硬盘上的文件").tag(ExistingFilesPolicy.preserve)
            Text("仅沿用内容一致的文件").tag(ExistingFilesPolicy.reuseIdentical)
            Text("按 Mac 源文件同步").tag(ExistingFilesPolicy.updateFromSource)
        }
        Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String {
        switch policy {
        case .preserve: "已在硬盘上的同名文件会列为待处理。"
        case .reuseIdentical: "内容一致的文件直接沿用，内容不同的文件会列为待处理。"
        case .updateFromSource: "内容一致的文件直接沿用。有差异时按源文件更新，硬盘上的原版保留 \(BackupJob.retentionDays) 天。"
        }
    }
}

struct TakeoverView: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @ViewState private var preview: TakeoverPreview?
    @ViewState private var choices: [String: TakeoverChoice] = [:]
    @ViewState private var working = false
    @ViewState private var error: String?

    private var canConfirm: Bool {
        guard let preview else { return false }
        return preview.resuming || preview.changes.allSatisfy {
            $0.kind != .blocked && ($0.kind != .conflict || choices[$0.path] != nil)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(symbol: "arrow.left.arrow.right.circle", title: "接管同步",
                        subtitle: "首次接管请选择空文件夹。已有源文件夹会先预览两端的差异。")
            VStack(alignment: .leading, spacing: 12) {
                Button("选择源文件夹并检查…") { inspect() }
                    .disabled(working)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let preview {
                    if preview.resuming { Text("将继续上次确认的接管操作。") }
                    if preview.changes.isEmpty { Text("两端文件内容一致。") }
                    List(preview.changes) { change in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(change.path).lineLimit(1).truncationMode(.middle).help(change.path)
                                Text(label(change.kind)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if change.kind == .conflict && !preview.resuming {
                                Picker("处理冲突", selection: Binding(get: { choices[change.path] }, set: { choices[change.path] = $0 })) {
                                    Text("请选择").tag(nil as TakeoverChoice?)
                                    Text("保留本机").tag(TakeoverChoice.local as TakeoverChoice?)
                                    Text("保留硬盘").tag(TakeoverChoice.disk as TakeoverChoice?)
                                    if change.canKeepBoth { Text("保留两份").tag(TakeoverChoice.both as TakeoverChoice?) }
                                }
                                .labelsHidden()
                                .fixedSize(horizontal: true, vertical: false)
                                .accessibilityLabel("处理 \(change.path) 的冲突")
                            }
                        }
                    }
                    .listStyle(.inset)
                    .frame(minHeight: 160)
                } else {
                    ContentUnavailableView("尚未检查", systemImage: "arrow.left.arrow.right",
                                           description: Text("选择源文件夹后，这里会列出两端需要处理的变化。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let error {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                        .lineLimit(3).help(error).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 26)
            .frame(maxHeight: .infinity)

            SheetActions(pending: working) {
                CapsuleButton(title: preview?.resuming == true ? "继续接管" : "对齐并接管",
                              systemImage: "arrow.left.arrow.right",
                              action: confirm)
                    .disabled(working || !canConfirm)
                    .frame(maxWidth: 300)
            }
        }
        .frame(width: 640, height: 560)
        .background(CardWindowBackground())
        .interactiveDismissDisabled(working)
    }

    private func label(_ kind: TakeoverChange.Kind) -> String {
        switch kind {
        case .receive: "按硬盘内容对齐本机"
        case .send: "保留本机变化，接管后备份"
        case .conflict: "两端都有变化"
        case .blocked: "请先处理名称或文件类型冲突"
        }
    }

    private func inspect() {
        Task {
            guard let url = await chooseFolder(title: "选择接管后的源文件夹", prompt: "选择", canCreate: true) else { return }
            working = true
            defer { working = false }
            preview = nil
            choices = [:]
            error = nil
            do { preview = try await model.engine.previewTakeover(source: url) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func confirm() {
        guard let preview, let job = model.job?.id else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let updated = try await model.coordinator.confirmTakeover(job: job, preview: preview.id, choices: choices)
                await model.updateSelection(model.coordinator.presentation, selecting: updated.id)
                model.page = .overview
                dismiss()
            } catch {
                self.error = error.localizedDescription
                self.preview = nil
            }
        }
    }
}

struct ActivityScreen: View {
    let model: AppModel
    @ViewState private var query = ""
    @ViewState private var selection: UUID?

    private var matching: [Activity] {
        if query.isEmpty { return model.activities }
        return model.activities.filter { $0.path.localizedStandardContains(query) ||
            $0.kind.title.localizedStandardContains(query) ||
            $0.detail?.localizedStandardContains(query) == true }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if model.activities.isEmpty {
                    ContentUnavailableView("暂无活动记录", systemImage: "list.bullet.rectangle",
                                           description: Text("每次备份的变化和需要处理的项目会显示在这里。"))
                } else if matching.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(matching, selection: $selection) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.kind.symbol)
                                .font(.title3)
                                .foregroundStyle(item.kind == .issue ? Color.orange : Color.accentColor)
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.path)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(item.detail ?? item.path)
                                HStack(spacing: 6) {
                                    Text(item.kind.title)
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                        .help(item.date.formatted(date: .long, time: .standard))
                                    if item.bytes > 0 {
                                        Text(byteCount(item.bytes)).monospacedDigit()
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 5)
                        .tag(item.id)
                        .accessibilityElement(children: .combine)
                    }
                    .listStyle(.inset)
                    .animation(.cardSpring, value: matching.map(\.id))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.cardSpring, value: model.activities.isEmpty)
            if let selection, let item = matching.first(where: { $0.id == selection }) {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.path)
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(height: 88)
                .scrollBounceBehavior(.basedOnSize)
                .cardTransition()
            }
        }
        .cardSurface()
        .padding(CardMetrics.spacing)
        .searchable(text: $query, prompt: "搜索活动")
    }
}

struct VersionHistoryScreen: View {
    let model: AppModel
    @ViewState private var query = ""
    @ViewState private var selection: UUID?

    private var matching: [HistoryItem] {
        if query.isEmpty { return model.versions }
        return model.versions.filter { $0.path.localizedStandardContains(query) ||
            $0.date.formatted(date: .abbreviated, time: .omitted).localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if model.versions.isEmpty {
                    ContentUnavailableView("暂无历史版本", systemImage: "clock.arrow.circlepath",
                                           description: Text("替换或删除的旧文件会在硬盘上保留 \(BackupJob.retentionDays) 天。"))
                        .frame(maxHeight: .infinity)
                } else if matching.isEmpty {
                    ContentUnavailableView.search(text: query).frame(maxHeight: .infinity)
                } else {
                    List(matching, selection: $selection) { item in
                        HStack(spacing: 10) {
                            Image(systemName: "doc")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.path)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(item.path)
                                Text("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(item.reason.title)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .help(item.date.formatted(date: .long, time: .standard))
                            }
                            Spacer(minLength: 0)
                            Text(byteCount(item.size))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                        .tag(item.id)
                        .accessibilityElement(children: .combine)
                        .contextMenu {
                            Button("恢复此版本…") { model.restore(item.id) }.disabled(!model.canRestore)
                        }
                    }
                    .listStyle(.inset)
                    .animation(.cardSpring, value: matching.map(\.id))
                }
            }
            Divider()
            ResponsiveActionRow {
                if model.restoring {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在恢复…").foregroundStyle(.secondary)
                    }
                } else {
                    Text("\(matching.count.formatted()) 个版本").foregroundStyle(.secondary)
                }
            } actions: {
                HStack(spacing: 8) {
                    Button("恢复当前备份…") { model.restore(nil) }
                        .disabled(!model.canRestore || model.progress.trackedFiles == 0)
                    Button("恢复所选版本…") { model.restore(selection) }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(!model.canRestore || !matching.contains(where: { $0.id == selection }))
                }
            }
            .padding(12)
        }
        .searchable(text: $query, prompt: "搜索文件或日期")
    }
}

struct AppSettings: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(symbol: "gearshape", title: "设置",
                        subtitle: "备份方式、登录启动与硬盘类型。")
            Form {
                Section("启动") {
                    Toggle("登录时启动 Backup Genius", isOn: Binding(
                        get: { model.loginEnabled }, set: { model.setLogin($0) }
                    ))
                    if model.loginNeedsApproval {
                        Button("在系统设置中批准") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Section("备份") {
                    Picker("连接已登记硬盘时", selection: Binding(
                        get: { model.askOnConnect }, set: { model.setAskOnConnect($0) }
                    )) {
                        Text("询问是否备份").tag(true)
                        Text("按任务设置自动备份").tag(false)
                    }
                    if let job = model.job {
                        Toggle("允许此任务自动同步", isOn: Binding(
                            get: { model.job?.automatic ?? false }, set: { model.setAutomatic($0) }
                        ))
                        .disabled(job.restoreOnly)
                        Toggle("备份完成后自动推出硬盘", isOn: Binding(
                            get: { model.job?.ejectAfterBackup == true }, set: { model.setEjectAfterBackup($0) }
                        ))
                        .disabled(job.restoreOnly || model.progress.state.busy || model.ejecting)
                        ExistingFilesOptions(policy: Binding(
                            get: { model.job?.existingFilesPolicy ?? .preserve }, set: { model.setExistingFilesPolicy($0) }
                        ))
                        .disabled(job.restoreOnly || model.progress.state.busy)
                        LabeledContent("历史保留", value: "\(BackupJob.retentionDays) 天")
                        if model.organizedStorage {
                            Label("备份目录已整理", systemImage: "checkmark.circle")
                        } else {
                            Button("整理备份目录…", action: model.organizeBackupDirectory)
                                .disabled(model.progress.state.busy || model.restoring || model.ejecting ||
                                          (model.volume == nil && model.progress.state != .needsAttention))
                        }
                    }
                    Button("设置备份…") {
                        openWindow(id: "main")
                        model.openBackupGuide()
                    }
                    .disabled(model.progress.state.busy || model.restoring || model.ejecting)
                }
                if let device = model.volume?.device { mediumPicker("备份硬盘类型", device) }
                if let device = model.sourceDevice { mediumPicker("源硬盘类型", device) }
            }
            .formStyle(.grouped)
        }
        .background(CardWindowBackground())
        .frame(width: 540, height: 600)
        .onAppear { model.refreshLoginStatus() }
    }

    private func mediumPicker(_ label: String, _ device: StorageDeviceInfo) -> some View {
        Picker(label, selection: Binding(
            get: { model.media[device.identifier.uppercased()] },
            set: { model.setMedium($0, device: device) }
        )) {
            Text("自动（\(device.medium.name)）").tag(Optional<StorageMedium>.none)
            Text("HDD").tag(Optional(StorageMedium.hdd))
            Text("SSD").tag(Optional(StorageMedium.ssd))
        }
        .disabled(model.busy || device.identifier.isEmpty)
    }
}
