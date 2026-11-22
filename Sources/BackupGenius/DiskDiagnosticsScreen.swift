import SwiftUI
import BackupCore

struct DiskDiagnosticsScreen: View {
    let model: AppModel

    var body: some View {
        CardPage {
            VStack(spacing: 12) {
                HeroArtwork(symbol: "externaldrive.badge.checkmark",
                            tint: model.healthReport?.warning == true ? .orange : .accentColor,
                            size: 76)
                Text(model.selectedDiskName ?? "硬盘检测")
                    .roundedTitle()
                    .multilineTextAlignment(.center)
                Text("按需读取硬盘健康信息并测量短时段读写速度，不会改写现有备份。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            InfoCard(title: "设备信息", systemImage: "externaldrive") {
                CardRow("硬盘", value: model.selectedDiskName ?? "尚未选择")
                if let report = model.healthReport {
                    CardRow("型号", value: report.model)
                    CardRow("连接方式", value: report.connection)
                    CardRow("介质", value: report.medium.name)
                    CardRow("健康报告") {
                        Text(report.health)
                            .foregroundStyle(report.warning ? .orange : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let temperature = report.temperature { CardRow("温度", value: "\(temperature) °C") }
                    if let used = report.percentageUsed { CardRow("厂家估算寿命已使用", value: "\(used)%") }
                    CardRow("记录方式") {
                        Text(report.recording).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("读取时间：\(report.checked.formatted(date: .abbreviated, time: .standard))。健康报告无法预测所有故障。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("连接备份硬盘后，可读取设备提供的健康报告。部分 USB 硬盘盒不传递 S.M.A.R.T. 信息。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                CapsuleButton(title: "读取健康信息", systemImage: "heart.text.square", fillsWidth: false) {
                    model.diagnose(speed: false)
                }
                .disabled(model.busy || model.diagnosing || !model.selectedDiskConnected)
            }

            InfoCard(title: "性能检测", systemImage: "gauge.with.dots.needle.33percent") {
                Text("使用 64 MiB 临时文件测量顺序读写与 4 KiB 随机读取延迟，结束后删除。检测期间暂停安排备份。短测会受到硬盘缓存影响，结果不代表长时间持续写入速度。")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
                if let speed = model.speedReport {
                    CardRow("顺序读取", value: "\(byteCount(Int64(speed.readBytesPerSecond)))/s")
                    CardRow("顺序写入（含落盘）", value: "\(byteCount(Int64(speed.writeBytesPerSecond)))/s")
                    CardRow("随机读取延迟", value: String(format: "%.2f ms", speed.randomReadMilliseconds))
                    Text(speed.checked.formatted(date: .abbreviated, time: .standard))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if model.diagnosing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在检测，请保持硬盘连接…").foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                CapsuleButton(title: "开始性能检测", systemImage: "speedometer", fillsWidth: false) {
                    model.diagnose(speed: true)
                }
                .disabled(model.busy || model.diagnosing || !model.selectedDiskConnected)
            }

            InfoCard(title: "备份优化", systemImage: "bolt.horizontal") {
                Text("机械硬盘按目录顺序单路写入；SSD 在源和目标均适合时使用最多四路。识别不到类型时使用保守的单路策略。可在设置中修正介质类型。")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct RestorePointsScreen: View {
    let model: AppModel
    @ViewState private var selection: UUID?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("回到一次完整备份").font(.headline)
                Text("恢复所选文件夹在该时间点的全部内容，保存到新文件夹。保留最近 \(BackupJob.retentionDays) 天及最后一个时间点。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider()
            if model.restorePoints.isEmpty {
                ContentUnavailableView("暂无可恢复的时间点", systemImage: "clock.arrow.circlepath",
                    description: Text("更新后完成一轮备份，即会建立第一个时间点。已有单文件旧版仍可在“历史版本”中恢复。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.restorePoints, selection: $selection) { point in
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.date.formatted(date: .abbreviated, time: .standard))
                                .font(.callout)
                                .monospacedDigit()
                            Text("\(point.files.formatted()) 个文件")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 5)
                    .tag(point.id)
                    .accessibilityElement(children: .combine)
                }
                .listStyle(.inset)
                .animation(.cardSpring, value: model.restorePoints.map(\.id))
                .accessibilityLabel("可完整恢复的备份时间点")
                Divider()
                ResponsiveActionRow {
                    Text(model.restoring ? "正在恢复…" : "\(model.restorePoints.count.formatted()) 个时间点")
                        .foregroundStyle(.secondary).font(.caption)
                } actions: {
                    Button("恢复此时间点…") {
                        if let selection { model.restore(nil, point: selection) }
                    }
                    .buttonBorderShape(.capsule)
                    .disabled(selection == nil || !model.canRestore)
                }
                .padding(12)
            }
        }
        .onChange(of: model.restorePoints.map(\.id), initial: true) { _, ids in
            if selection == nil || !ids.contains(selection!) { selection = ids.first }
        }
    }
}
