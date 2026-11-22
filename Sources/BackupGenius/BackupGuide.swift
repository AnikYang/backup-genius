import SwiftUI
import BackupCore

struct BackupGuide: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    var restart: GuideRestart? = nil
    @ViewState private var step = 0
    @ViewState private var disk: URL?
    @ViewState private var volume: VolumeInfo?
    @ViewState private var sources: [URL] = []
    @ViewState private var preview: BackupSetupPreview?
    @ViewState private var groups: [UUID: String] = [:]
    @ViewState private var automatic = true
    @ViewState private var eject = true
    @ViewState private var login = false
    @ViewState private var working = false
    @ViewState private var error: String?
    @ViewState private var forward = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let titles = ["选择备份硬盘", "确认备份主目录", "选择要备份的文件夹", "预览备份映射"]
    private let subtitles = [
        "备份会存放在这块外置硬盘上，下次接入时自动识别。",
        "所有文件夹的副本统一放进硬盘上的 BackupGenius 主目录。",
        "可以一次选择多个文件夹，同名的来源会自动分组。",
        "确认每个来源对应的备份位置，然后立即开始第一轮备份。"
    ]
    private let symbols = ["externaldrive.badge.plus", "folder.badge.gearshape",
                           "folder.badge.plus", "arrow.triangle.2.circlepath"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                HeroArtwork(symbol: symbols[step], size: 76)
                    .animation(.cardSpring, value: step)
                VStack(spacing: 7) {
                    Text(step == 0 && restart != nil ? "重新设置备份硬盘" : titles[step])
                        .roundedTitle()
                        .multilineTextAlignment(.center)
                    Text(step == 0 && restart != nil ? "已认出这块硬盘，但原备份目录或配置文件找不到了。重新选择来源并确认后，将建立新的备份；盘上已有文件会保留。" : subtitles[step])
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 420)
                }
                .id(step)
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                HStack(spacing: 7) {
                    ForEach(titles.indices, id: \.self) { index in
                        Circle()
                            .fill(index == step ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.top, 4)
                .accessibilityLabel("第 \(step + 1) 步，共 \(titles.count) 步")
            }
            .padding(.top, 24)
            .padding(.bottom, 16)
            .padding(.horizontal, 24)

            Form {
                switch step {
                case 0:
                    Section("外置硬盘") {
                        if let volume {
                            LabeledContent(volume.name, value: "\(volume.format.name) · \(volume.device.medium.name)")
                            LabeledContent("可用空间", value: byteCount(volume.availableBytes))
                        }
                        if let restart, disk == nil { LabeledContent("已登记的硬盘", value: restart.mount.lastPathComponent) }
                        Button(restart == nil ? "选择已连接的硬盘…" : "授权这块硬盘…", action: pickDisk)
                    }
                case 1:
                    Section("主目录") {
                        LabeledContent("文件夹名称", value: BackupSet.folderName)
                        if let disk {
                            let path = disk.appending(path: BackupSet.folderName).path
                            LabeledContent("位置") {
                                Text(path).lineLimit(2).truncationMode(.middle).help(path)
                            }
                        }
                        Text("开始备份时，Backup Genius 会创建或打开这个主目录。")
                            .foregroundStyle(.secondary)
                    }
                case 2:
                    Section("源文件夹") {
                        ForEach(sources, id: \.self) { source in
                            HStack {
                                Label {
                                    Text(source.path).lineLimit(2).truncationMode(.middle)
                                } icon: {
                                    Image(systemName: "folder")
                                }
                                .help(source.path)
                                Spacer(minLength: 0)
                                Button("移除", systemImage: "minus.circle") { sources.removeAll { $0 == source } }
                                    .labelStyle(.iconOnly)
                                    .fixedSize()
                                    .accessibilityLabel("移除 \(source.lastPathComponent)")
                            }
                        }
                        Button("添加文件夹…", systemImage: "plus", action: pickSources)
                    }
                default:
                    Section("源文件夹与备份位置") {
                        if restart != nil {
                            Text("新任务从本轮开始记录历史。确认后，原任务将停止运行。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(preview?.rows ?? []) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                let source = row.source?.path ?? row.name
                                Text(source).font(.subheadline)
                                    .lineLimit(2).truncationMode(.middle).help(source)
                                if !row.group.isEmpty {
                                    TextField("来源分组", text: Binding(
                                        get: { groups[row.id] ?? row.group },
                                        set: { groups[row.id] = $0 }
                                    ))
                                }
                                let group = groups[row.id] ?? row.group
                                let target = group.isEmpty ? row.name : "\(group)/\(row.name)"
                                Text("BackupGenius/\(target)").font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(2).truncationMode(.middle).help("BackupGenius/\(target)")
                                if let previous = row.previousFolder, previous != target {
                                    Text("将已有备份从 \(previous) 移到此处")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Section("备份规则") {
                        Toggle("允许自动同步", isOn: $automatic)
                        Toggle("全部完成后自动推出硬盘", isOn: $eject)
                        Toggle("登录时启动", isOn: $login)
                        LabeledContent("旧版保留", value: "\(BackupJob.retentionDays) 天")
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .disabled(working)
            .id(step)
            .clipped()
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
            ))

            VStack(spacing: 14) {
                if working {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在准备备份")
                }
                CapsuleButton(title: step == 3 ? "开始备份" : "继续",
                              systemImage: step == 3 ? "arrow.clockwise" : "arrow.right",
                              action: advance)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || (step == 0 && disk == nil) || (step == 2 && sources.isEmpty))
                    .frame(maxWidth: 300)
                HStack(spacing: 22) {
                    if step > 0 {
                        TextActionButton(title: "上一步", systemImage: "chevron.left") {
                            error = nil
                            forward = false
                            step -= 1
                        }
                        .disabled(working)
                    }
                    TextActionButton(title: "取消", tint: .secondary) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 18)
        }
        .frame(width: 560, height: 620)
        .background(CardWindowBackground())
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .cardSpring, value: step)
        .interactiveDismissDisabled(working)
        .onAppear { login = model.loginEnabled }
        .onDisappear {
            if let preview { Task { await model.coordinator.discardSetup(preview.id) } }
        }
    }

    private func pickDisk() {
        Task {
            guard let chosen = await chooseFolder(title: "选择外置硬盘根目录", prompt: "选择",
                                                   startingAt: restart?.mount ?? model.volume?.mount ?? URL(filePath: "/Volumes")) else { return }
            working = true
            defer { working = false }
            do {
                let info = try await Task.detached(priority: .utility) {
                    let access = chosen.startAccessingSecurityScopedResource()
                    defer { if access { chosen.stopAccessingSecurityScopedResource() } }
                    let info = try VolumeInfo.inspect(chosen)
                    guard info.isExternal, chosen.resolvingSymlinksInPath().path == info.mount.resolvingSymlinksInPath().path else {
                        throw BackupError.message("请选择外置硬盘的根目录")
                    }
                    return info
                }.value
                if let restart, info.identifier.caseInsensitiveCompare(restart.volumeID) != .orderedSame {
                    throw BackupError.message("请选择「\(restart.mount.lastPathComponent)」对应的原硬盘。")
                }
                disk = chosen
                volume = info
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func pickSources() {
        Task {
            let chosen = await chooseFolders(title: "选择要备份的文件夹", prompt: "添加")
            for source in chosen where !sources.contains(source) { sources.append(source) }
            error = nil
        }
    }

    private func advance() {
        error = nil
        forward = true
        guard step >= 2 else { step += 1; return }
        guard let disk else { return }
        working = true
        Task {
            defer { working = false }
            do {
                if step == 2 {
                    preview = try await model.coordinator.previewSetup(volumeRoot: disk, sources: sources, replacing: restart?.job)
                    groups = [:]
                    step = 3
                } else if let preview {
                    let result = try await model.coordinator.confirmSetup(preview.id, groups: groups,
                                                                         automatic: automatic, ejectAfterBackup: eject)
                    let snapshot = await model.coordinator.presentation
                    if let id = result.mappings.first(where: { mapping in
                        preview.rows.contains(where: { $0.id == mapping.id && $0.previousFolder == nil })
                    })?.job {
                        model.updateSelection(snapshot, selecting: id)
                        if !automatic { Task { await model.coordinator.sync(id) } }
                    } else {
                        model.updateSelection(snapshot)
                    }
                    if login != model.loginEnabled { model.setLogin(login) }
                    model.page = .overview
                    dismiss()
                    await model.requestBackupNotificationPermission()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
