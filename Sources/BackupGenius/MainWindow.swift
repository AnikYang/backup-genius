import SwiftUI
import AppKit
import BackupCore

extension SyncState {
    var title: String {
        switch self {
        case .unconfigured: "尚未设置备份"
        case .disconnected: "等待硬盘"
        case .ready: "硬盘已连接"
        case .checking: "正在检查变化"
        case .syncing: "正在同步"
        case .recovering: "正在恢复中断的同步"
        case .savingPoint: "正在保存备份时间点"
        case .verifying: "正在校验备份"
        case .upToDate: "已同步"
        case .paused: "备份已暂停"
        case .needsAttention: "需要处理"
        case .takeoverRequired: "等待接管"
        case .ejecting: "正在安全推出"
        case .ejected: "硬盘已推出"
        }
    }

    var symbol: String {
        switch self {
        case .upToDate: "checkmark.shield"
        case .disconnected: "externaldrive.badge.minus"
        case .unconfigured, .ready: "externaldrive"
        case .checking, .verifying: "magnifyingglass"
        case .syncing, .recovering, .savingPoint: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle"
        case .needsAttention: "exclamationmark.triangle"
        case .takeoverRequired: "arrow.left.arrow.right.circle"
        case .ejecting, .ejected: "eject"
        }
    }

    /// 产品图右下角的小徽章，像配对卡片上的连接指示。
    var badge: String {
        switch self {
        case .upToDate: "checkmark"
        case .disconnected, .unconfigured: "minus"
        case .ready: "bolt.horizontal"
        case .checking, .verifying: "magnifyingglass"
        case .syncing, .recovering, .savingPoint: "arrow.triangle.2.circlepath"
        case .paused: "pause.fill"
        case .needsAttention, .takeoverRequired: "exclamationmark"
        case .ejecting, .ejected: "eject.fill"
        }
    }

    var color: Color {
        switch self {
        case .upToDate, .ejected: .green
        case .needsAttention, .takeoverRequired: .orange
        case .disconnected, .paused, .unconfigured: .secondary
        default: .accentColor
        }
    }
}

extension Activity.Kind {
    var title: String {
        switch self {
        case .added: "新增"
        case .updated: "修改"
        case .moved: "移动"
        case .deleted: "移入历史"
        case .issue: "需处理"
        case .recovered: "中断恢复"
        case .verified: "已校验"
        }
    }

    var symbol: String {
        switch self {
        case .added: "plus.circle"
        case .updated: "pencil.circle"
        case .moved: "arrow.right.circle"
        case .deleted: "archivebox"
        case .issue: "exclamationmark.circle"
        case .recovered: "arrow.uturn.backward.circle"
        case .verified: "checkmark.seal"
        }
    }
}

func byteCount(_ count: Int64) -> String {
    count == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}

func backupTiming(_ progress: SyncProgress, following: Double?) -> String {
    let rate = progress.writeBytesPerSecond.map { "\(byteCount(Int64(min(max(0, $0), 1e18))))/s" } ?? "测量中"
    let speed = progress.state == .savingPoint ? "归档写入" : "写入速度"
    let prefix = "\(speed) \(rate) · "
    guard let active = progress.estimatedSecondsRemaining, active.isFinite else {
        return prefix + "剩余时间估算中"
    }
    let seconds = max(1, min(active + (following ?? 0), 365 * 86400))
    let duration: String
    if seconds >= 3600 {
        let minutes = Int((seconds / 60).rounded())
        duration = minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    } else if seconds >= 60 { duration = "\(Int((seconds / 60).rounded())) 分钟" }
    else { duration = "\(Int(seconds.rounded(.up))) 秒" }
    return prefix + (following == nil ? "本文件夹约剩 \(duration)，其余待估算" : "本轮备份约剩 \(duration)")
}

struct MainWindow: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: AppModel
    @ViewState private var previousPage = Page.overview

    private var pageForward: Bool {
        let order = Page.allCases
        let current = order.firstIndex(of: model.page) ?? 0
        let previous = order.firstIndex(of: previousPage) ?? 0
        return current >= previous
    }

    var body: some View {
        ZStack {
            Group {
                switch model.page {
                case .overview: Overview(model: model)
                case .activity: ActivityScreen(model: model)
                case .history: HistoryScreen(model: model)
                case .disk: DiskDiagnosticsScreen(model: model)
                }
            }
            .id(model.page)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .move(edge: pageForward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: pageForward ? .leading : .trailing).combined(with: .opacity)
            ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(CardWindowBackground())
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .cardSpring, value: model.page)
        .navigationTitle("Backup Genius")
        .toolbar {
            ToolbarItem(placement: .navigation) { diskPicker }
            ToolbarItem(placement: .principal) { pagePicker }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if model.job != nil {
                        Button("在 Finder 中打开", action: model.openFolder)
                            .disabled(model.volume == nil || model.ejecting)
                        Button("完整校验", action: model.verify).disabled(!model.canSync)
                        Divider()
                    }
                    Button("新手引导…") { model.openBackupGuide() }.disabled(model.busy)
                    Button("打开已有备份…") { model.setup = .existing }.disabled(model.busy)
                    if model.job?.setID == nil, model.job != nil {
                        Button("更改备份…") { model.setup = .configure }
                            .disabled(model.busy || model.restoring || model.ejecting)
                    } else if let mapping = model.selectedMapping {
                        Button(mapping.enabled ? "停用此备份" : "启用此备份") { model.setMappingEnabled(!mapping.enabled) }
                            .disabled(model.busy || model.volume == nil || model.job?.restoreOnly == true)
                    }
                    Divider()
                    SettingsLink { Text("设置…") }
                } label: {
                    Label("更多备份操作", systemImage: "ellipsis.circle")
                }
                .help("更多备份操作")
            }
        }
        .onAppear {
            let action = openWindow
            model.openBackupWindow = {
                action(id: "main")
                NSApp.activate()
            }
        }
        .onChange(of: model.page) { old, _ in
            previousPage = old
            model.loadRecords()
        }
        .sheet(item: $model.setup) { mode in
            switch mode {
            case .guide: BackupGuide(model: model)
            case .restartGuide: BackupGuide(model: model, restart: model.guideRestart)
            case .takeover: TakeoverView(model: model)
            case .configure, .existing: SetupView(model: model, mode: mode)
            }
        }
        .alert("需要处理", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("好", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var diskPicker: some View {
        Picker(selection: Binding(
            get: { model.selectedDiskID }, set: { if let id = $0 { model.selectDisk(id) } }
        )) {
            ForEach(model.disks) { disk in
                Text(model.diskLabel(disk)).tag(Optional(disk.id))
            }
        } label: {
            Label(model.selectedDiskName ?? "备份硬盘", systemImage: "externaldrive")
                .lineLimit(1)
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 150)
        .disabled(model.disks.isEmpty)
        .help(model.selectedDisk.map { model.diskLabel($0) } ?? "选择备份硬盘")
    }

    private var pagePicker: some View {
        Picker("页面", selection: Binding(
            get: { model.page }, set: { model.page = $0 }
        )) {
            ForEach(Page.allCases) { page in
                Image(systemName: page.symbol)
                    .tag(page)
                    .help(page.title)
                    .accessibilityLabel(page.title)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct Overview: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let job = model.job {
            CardPage(width: 560) {
                hero(job).staggered(0)
                if model.foldersOnSelectedDisk.count > 1 || job.setID != nil {
                    foldersCard(job).cardTransition().staggered(1)
                }
                if !job.restoreOnly { observationCard.cardTransition().staggered(2) }
                routeCard(job).staggered(3)
                if model.displayedProgress.elapsedSeconds > 0 || model.displayedProgress.state.busy {
                    metricsCard.cardTransition().staggered(4)
                }
                if model.progress.unmanaged > 0 || model.progress.issueCount > 0 {
                    noticesCard.cardTransition().staggered(5)
                }
                Text("保留旧版 \(BackupJob.retentionDays) 天 · 支持 \(job.format.name) 备份")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }
            .spring(state)
            .spring(model.selectedFolder)
        } else {
            VStack {
                Spacer(minLength: 0)
                empty
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 配对卡片

    private var state: SyncState { model.displayedProgress.state }

    private var heroTitle: String {
        model.selectedDiskName ?? model.job?.volumeName ?? "Backup Genius"
    }

    private var headline: String {
        if model.ejecting { return "正在安全推出" }
        if model.selectedDiskPrompt != nil { return "等待确认备份" }
        return state == .disconnected && model.selectedDiskConnected ? "硬盘已连接" : state.title
    }

    private func hero(_ job: BackupJob) -> some View {
        PairingCard(artwork: {
            InteractiveDrive()
        }, title: heroTitle, subtitle: statusDetail) {
            VStack(spacing: 16) {
                StatusPill(title: headline, symbol: state.symbol, tint: state.color)
                    .spring(headline)
                if let running = model.folders.first(where: { $0.id == model.runningFolder }),
                   running.id != model.selectedFolder, running.job.volumeID == job.volumeID {
                    Text("当前正在处理：\(running.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(running.title)
                }
                if state.busy || model.ejecting { progressDetail.cardTransition() }
                if let volume = model.volume, volume.totalBytes > 0 {
                    VStack(spacing: 6) {
                        ProgressView(value: min(1, max(0, 1 - Double(volume.availableBytes) / Double(volume.totalBytes))))
                            .tint(.secondary)
                            .accessibilityLabel("已使用空间")
                        Text("\(volume.format.name) · 可用 \(byteCount(volume.availableBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 320)
                    .cardTransition()
                }
            }
            .padding(.top, 14)
        } actions: {
            VStack(spacing: 16) {
                primaryButton(job)
                    .frame(maxWidth: 300)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 20) {
                    if let prompt = model.selectedDiskPrompt {
                        TextActionButton(title: "稍后", tint: .secondary) {
                            model.respondToBackupPrompt(prompt.id, backup: false)
                        }
                    }
                    if model.progress.needsTargetSelection == true && model.selectedDiskConnected && !job.restoreOnly && job.setID == nil {
                        TextActionButton(title: "找回原备份…", action: model.chooseBackupLocation)
                            .disabled(model.busy)
                    }
                    if model.canPause && (state.busy || state == .paused) && model.selectedDiskPrompt == nil {
                        TextActionButton(title: state == .paused ? "继续备份" : "暂停备份",
                                         systemImage: state == .paused ? "play" : "pause",
                                         action: model.togglePause)
                    }
                    TextActionButton(title: "安全推出", systemImage: "eject", tint: .secondary, action: model.eject)
                        .disabled(!model.canEject)
                }
            }
        }
        .animation(.cardSpring, value: state)
    }

    @ViewBuilder
    private func primaryButton(_ job: BackupJob) -> some View {
        if model.progress.needsTargetSelection == true && model.selectedDiskConnected && !job.restoreOnly {
            CapsuleButton(title: "将此硬盘重新设为备份盘…", systemImage: "externaldrive.badge.plus",
                          action: model.offerRestartGuide).disabled(model.busy)
        } else if let prompt = model.selectedDiskPrompt {
            CapsuleButton(title: "立即备份", systemImage: "arrow.clockwise") {
                model.respondToBackupPrompt(prompt.id, backup: true)
            }
        } else if model.progress.needsTargetSelection == true && model.selectedDiskConnected && job.setID == nil {
            CapsuleButton(title: "选择原备份位置…", systemImage: "folder.badge.questionmark") {
                model.chooseBackupLocation()
            }.disabled(model.busy)
        } else if state == .takeoverRequired || (job.restoreOnly && job.format == .exfat && model.volume != nil) {
            CapsuleButton(title: "预览接管…", systemImage: "arrow.left.arrow.right") { model.setup = .takeover }
        } else if job.restoreOnly {
            CapsuleButton(title: "恢复当前备份…", systemImage: "arrow.uturn.backward") { model.restore(nil) }
                .disabled(!model.canRestore)
        } else if state == .paused {
            CapsuleButton(title: "继续备份", systemImage: "play.fill", action: model.togglePause)
                .disabled(!model.canPause)
        } else {
            CapsuleButton(title: state.busy ? "正在备份" : "立即同步",
                          systemImage: state.busy ? "arrow.triangle.2.circlepath" : "arrow.clockwise",
                          action: model.sync)
                .disabled(!model.canSync)
        }
    }

    private var progressDetail: some View {
        let progress = model.displayedProgress
        return VStack(spacing: 10) {
            if let fraction = progress.fraction, !model.ejecting {
                ProgressView(value: fraction)
                    .tint(.accentColor)
                    .frame(maxWidth: 320)
                    .animation(.easeInOut(duration: 0.25), value: fraction)
                Text("\(progress.processed.formatted()) / \(progress.planned.formatted()) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(headline)
            }
            if !model.ejecting && [.checking, .verifying, .syncing, .savingPoint].contains(state) {
                Text(state == .checking || state == .verifying ? "剩余时间估算中" : backupTiming(progress, following: model.followingSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let path = progress.currentPath {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 360)
                    .help(path)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var statusDetail: String {
        let progress = model.displayedProgress
        if model.ejecting { return "正在等待当前更新完成并释放硬盘。" }
        if let message = progress.message { return message }
        switch progress.state {
        case .disconnected:
            if model.selectedDiskConnected {
                return model.selectedDiskPrompt != nil
                    ? "已连接，可备份 \(model.selectedDiskPrompt?.folderCount ?? 0) 个文件夹。确认后处理已记录的变化。" : "可立即备份或校验。"
            }
            return "连接 \(model.selectedDiskName ?? "备份硬盘") 以继续。"
        case .ready:
            return model.job?.restoreOnly == true ? "可浏览历史版本和恢复当前备份。" :
                (model.selectedDiskPrompt == nil && model.job?.automatic == true ? "正在等待备份。" : "可手动开始备份。")
        case .checking:
            return "已检查 \(progress.examined.formatted()) 项"
        case .verifying:
            return "正在比对文件内容与校验值。"
        case .syncing:
            return "\(max(0, progress.planned - progress.processed).formatted()) 项待处理"
        case .savingPoint: return "正在保存可独立恢复的文件版本。"
        case .recovering:
            return "正在恢复上次未提交的更新。"
        case .upToDate:
            if let last = progress.lastSuccess {
                return "最近检查 \(last.formatted(date: .abbreviated, time: .shortened))"
            }
            return "最新备份可用。"
        case .paused: return "随时可以继续检查和同步。"
        case .needsAttention: return "打开活动记录查看需要处理的项目。"
        case .takeoverRequired: return "先对齐本机文件夹与备份内容，再继续自动同步。"
        case .ejecting: return "正在安全卸载备份硬盘。"
        case .ejected: return "重新连接硬盘即可继续备份。"
        case .unconfigured: return "选择要备份的文件夹。"
        }
    }

    // MARK: 分组卡片

    private func foldersCard(_ job: BackupJob) -> some View {
        InfoCard(title: "所属文件夹", systemImage: "folder") {
            if model.foldersOnSelectedDisk.count > 1 {
                Picker("所属文件夹", selection: Binding(
                    get: { model.selectedFolder }, set: { if let id = $0 { model.selectFolder(id) } }
                )) {
                    ForEach(model.foldersOnSelectedDisk) { folder in
                        Text(folder.title).tag(Optional(folder.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.folders.first(where: { $0.id == model.selectedFolder })?.title ?? "所属文件夹")
            }
            if job.setID != nil {
                ForEach(model.foldersOnSelectedDisk.filter { $0.job.setID == job.setID }) { folder in
                    Button { model.selectFolder(folder.id) } label: {
                        HStack(spacing: 12) {
                            Label {
                                Text(folder.title).lineLimit(1).truncationMode(.middle)
                            } icon: {
                                Image(systemName: "folder")
                            }
                            Spacer(minLength: 0)
                            if folder.id == model.selectedFolder {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                                    .transition(.scale.combined(with: .opacity))
                            }
                            Text(folder.mapping?.enabled == false ? "已停用" : folder.snapshot.progress.state.title)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(folder.title)
                    .spring(model.selectedFolder)
                }
            }
            TextActionButton(title: "添加备份文件夹…", systemImage: "plus") { model.openBackupGuide() }
                .disabled(model.busy)
        }
    }

    private var observationCard: some View {
        InfoCard(title: model.progress.sourceObservation ?? "准备记录文件变化", systemImage: "waveform.path") {
            Text(model.displayedProgress.state.busy ? "同步期间的新变化会继续记录，留待下一轮处理。" :
                 (model.progress.sourceNeedsScan ? "事件记录需要补充核对；连接后自动处理。" :
                  "已记录 \(model.progress.pendingSourcePaths.formatted()) 个待核对路径，硬盘断开时继续记录。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func routeCard(_ job: BackupJob) -> some View {
        InfoCard(title: "备份路径", systemImage: "arrow.triangle.2.circlepath") {
            let target = FolderTile(role: "目标文件夹", title: job.target.lastPathComponent,
                                    path: job.target.path, icon: "externaldrive.fill")
            if job.restoreOnly {
                target
            } else {
                let source = FolderTile(role: "源文件夹", title: job.source.lastPathComponent,
                                        path: job.source.path, icon: "folder.fill")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        source
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("同步到")
                        target
                    }
                    VStack(spacing: 10) {
                        source
                        Image(systemName: "arrow.down")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("同步到")
                        target
                    }
                }
            }
            HStack {
                Label("保留旧版 \(BackupJob.retentionDays) 天", systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                TextActionButton(title: "打开备份", systemImage: "folder", action: model.openFolder)
                    .disabled(model.volume == nil || model.progress.state.busy)
            }
        }
    }

    private var metricsCard: some View {
        let progress = model.displayedProgress
        return InfoCard(title: "本次同步", systemImage: "chart.bar") {
            HStack(spacing: 0) {
                Metric(name: "已跳过", value: progress.skipped.formatted(), unit: "个未变化文件")
                Divider().frame(height: 46)
                Metric(name: "最新副本写入", value: byteCount(progress.latestWrittenBytes), unit: "文件数据")
                Divider().frame(height: 46)
                Metric(name: "历史数据写入", value: byteCount(progress.historyWrittenBytes), unit: "已归档的数据")
            }
            if let reused = progress.reusedFiles, reused > 0 {
                Label("已沿用 \(reused.formatted()) 个一致的文件或链接", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var noticesCard: some View {
        InfoCard {
            if model.progress.issueCount > 0 {
                Label("\(model.progress.issueCount) 个项目需要处理", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
            if model.progress.unmanaged > 0 {
                Label("备份目录中有未纳入任务的文件，已保留", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    private var empty: some View {
        PairingCard(artwork: {
            InteractiveDrive()
        }, title: "连接硬盘，即可备份",
           subtitle: "选好外置硬盘和要备份的文件夹。再次连接已登记的硬盘时，Backup Genius 会提示你开始备份。") {
            EmptyView()
        } actions: {
            VStack(spacing: 16) {
                CapsuleButton(title: "新手引导…", systemImage: "sparkles") { model.openBackupGuide() }
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: 280)
                TextActionButton(title: "打开已有备份…") { model.setup = .existing }
                Label("支持 APFS 与 exFAT", systemImage: "externaldrive")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: CardMetrics.heroWidth)
    }
}

private struct FolderTile: View {
    let role: String
    let title: String
    let path: String
    let icon: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(role).font(.caption2).foregroundStyle(.secondary)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(path).font(.caption2).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: CardMetrics.innerRadius))
        .help(path)
        .accessibilityElement(children: .combine)
    }
}

private struct Metric: View {
    let name: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .center, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }
}

struct ResponsiveActionRow<Caption: View, Actions: View>: View {
    @ViewBuilder let caption: Caption
    @ViewBuilder let actions: Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                caption
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                caption
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
