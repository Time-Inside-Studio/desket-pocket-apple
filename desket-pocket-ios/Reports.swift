import SwiftUI

#if os(iOS)
    import UIKit
#endif

struct UsagePage: View {
    @State private var records: [UsageRecord] = []
    @State private var hasUnsaved = false
    @State private var page = 0
    @State private var confirmClear = false
    private let pageSize = 20

    private var groupedByProvider: [(provider: String, items: [UsageRecord])] {
        Dictionary(grouping: records, by: { $0.provider.isEmpty ? "未知服务" : $0.provider })
            .map { ($0.key, $0.value) }
            .sorted { totalTokens($0.items) > totalTokens($1.items) }
    }

    private func sum(_ items: [UsageRecord], _ keyPath: KeyPath<UsageRecord, Int64?>) -> Int64 {
        items.reduce(0) { $0 + ($1[keyPath: keyPath] ?? 0) }
    }

    private func totalTokens(_ items: [UsageRecord]) -> Int64 {
        sum(items, \.total)
    }

    private func averageMs(_ items: [UsageRecord]) -> String {
        guard !items.isEmpty else { return "—" }
        let avg = items.reduce(Int64(0)) { $0 + $1.durationMs } / Int64(items.count)
        return avg.formatted()
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(totalTokens(records).formatted())
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit()
                        Text("Token")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        statBadge("输入", sum(records, \.input).formatted())
                        statBadge("输出", sum(records, \.output).formatted())
                        statBadge("请求", "\(records.count) 次")
                        statBadge("均值", "\(averageMs(records)) ms")
                    }
                    let incomplete = records.filter { $0.input == nil || $0.output == nil }.count
                    if incomplete > 0 {
                        Text("其中 \(incomplete) 次请求缺少服务返回的完整 Token 用量。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if hasUnsaved {
                        Label("部分请求暂存于内存，请检查存储空间。", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("本机用量总览")
            } footer: {
                Text("仅记录服务域名、模型名、功能类别、耗时与字符/Token 统计，不保存对话原文或密钥。")
            }

            ForEach(groupedByProvider, id: \.provider) { group in
                Section("\(group.provider) · \(totalTokens(group.items).formatted()) Token") {
                    let byModel = Dictionary(grouping: group.items, by: \.model)
                        .map { ($0.key, $0.value) }
                        .sorted { totalTokens($0.1) > totalTokens($1.1) }
                    ForEach(byModel, id: \.0) { modelName, items in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(modelName).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(totalTokens(items).formatted()) Token")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.indigo)
                            }
                            Text(
                                "输入 \(sum(items, \.input).formatted()) · 输出 \(sum(items, \.output).formatted()) · \(items.count) 次 · 均耗时 \(averageMs(items)) ms"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !records.isEmpty {
                Section("请求明细（第 \(page + 1) / \(max(1, (records.count + pageSize - 1) / pageSize)) 页）") {
                    if records.count > pageSize {
                        HStack {
                            Button("上一页") { page = max(0, page - 1) }
                                .buttonStyle(.bordered)
                                .disabled(page == 0)
                            Spacer()
                            Button("下一页") { page += 1 }
                                .buttonStyle(.bordered)
                                .disabled((page + 1) * pageSize >= records.count)
                        }
                    }
                    let slice = Array(records.dropFirst(page * pageSize).prefix(pageSize))
                    ForEach(slice) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(row.character.isEmpty ? "全局" : row.character) / \(row.featureLabel)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(row.statusLabel)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        (row.status == "success" ? Color.green : (row.status == "cancelled" ? .orange : .red))
                                            .opacity(0.15),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(row.status == "success" ? .green : (row.status == "cancelled" ? .orange : .red))
                            }
                            Text("\(row.model) · \(row.provider) · \(row.durationMs) ms")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            let date = Date(timeIntervalSince1970: Double(row.time) / 1000)
                            Text(
                                "\(date.formatted(date: .abbreviated, time: .shortened)) · 输入 \(row.inputLength) 字 / 输出 \(row.outputLength) 字 · ↑ \(row.input.map { $0.formatted() } ?? "—") ↓ \(row.output.map { $0.formatted() } ?? "—")"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } else {
                Section {
                    ContentUnavailableView("暂无模型请求记录", systemImage: "chart.bar", description: Text("使用在线对话、对话辅助、连接测试或记忆整理后，这里会统计用量明细。"))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .grouped()
        .onAppear { reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("刷新", systemImage: "arrow.clockwise") { reload() }
            }
            if !records.isEmpty {
                ToolbarItem(placement: .secondaryAction) {
                    Button("清空记录", systemImage: "trash", role: .destructive) { confirmClear = true }
                }
            }
        }
        .confirmationDialog("清空所有本机用量明细？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                UsageJournal.shared.clear()
                reload()
            }
        }
    }

    private func reload() {
        let data = UsageJournal.shared.read()
        records = data.records
        hasUnsaved = data.hasUnsaved
        page = 0
    }

    private func statBadge(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
    }
}

struct FeedbackPage: View {
    @Environment(Pocket.self) private var app
    @AppStorage("miniEnabled") private var miniEnabled = false
    @AppStorage("miniHidden") private var miniHidden = false
    @AppStorage("widgetSharing") private var widgetSharing = false
    @AppStorage("motionFPS") private var fps = 24
    @State private var topic = "对话与模型"
    @State private var frequency = "偶尔"
    @State private var details = ""
    @State private var diagnostics = ""
    @State private var copied = false

    private let topics = ["对话与模型", "迷你陪伴与小组件", "耗电与动作", "设备同步", "资源与立绘", "其他"]
    private let frequencies = ["首次", "偶尔", "每次"]

    private var fullReport: String {
        guard !diagnostics.isEmpty else { return "" }
        let body = details.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(topic) · \(frequency)\n" + (body.isEmpty ? "" : "\(body)\n") + diagnostics
    }

    var body: some View {
        Form {
            Section {
                Picker("问题分类", selection: $topic) {
                    ForEach(topics, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: topic) { diagnostics = "" }

                Picker("出现频率", selection: $frequency) {
                    ForEach(frequencies, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    TextField("操作步骤、实际表现和预期结果", text: $details, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: details) { _, val in
                            if val.count > 1200 { details = String(val.prefix(1200)) }
                        }
                    Text("\(details.count) / 1200 字")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button(diagnostics.isEmpty ? "开始快速调查" : "重新调查", systemImage: "stethoscope") {
                    withAnimation(.snappy) { diagnostics = buildDiagnostics() }
                }
                .buttonStyle(.borderedProminent)
            } header: {
                Text("快速调查与诊断")
            } footer: {
                Text("自动检查本机脱敏状态并生成排查建议。不会包含 API 密钥、接口地址、聊天内容或电脑地址。")
            }

            if !diagnostics.isEmpty {
                Section {
                    Text(fullReport)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)

                    HStack(spacing: 12) {
                        Button(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            #if os(iOS)
                                UIPasteboard.general.string = fullReport
                            #endif
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        }
                        .buttonStyle(.bordered)

                        ShareLink(item: fullReport) {
                            Label("分享报告", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } header: {
                    Text("脱敏报告预览")
                } footer: {
                    Text("请核对上方手动填写的描述中是否包含个人信息，确认后再分享。")
                }
            }
        }
    }

    private func buildDiagnostics() -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let suggestion: String
        switch topic {
        case "对话与模型":
            if app.service.base.isEmpty {
                suggestion = "在「链接与模型」填写 HTTPS 服务地址并保存。"
            } else if !app.service.enabled {
                suggestion = "在「链接与模型」开启在线文字聊天。"
            } else {
                suggestion = "在「链接与模型」点击「测试连接」，核对服务返回状态与模型名。"
            }
        case "迷你陪伴与小组件":
            if !miniEnabled && !widgetSharing {
                suggestion = "在「设置」中开启「应用内迷你陪伴」或「共享陪伴状态」。"
            } else if miniHidden {
                suggestion = "在「设置」中点击「恢复显示」重新呼出迷你陪伴。"
            } else if app.current == nil {
                suggestion = "从角色库启动角色后，迷你陪伴、小组件与实时活动才会展示状态。"
            } else {
                suggestion = "检查系统小组件刷新预算与实时活动系统权限。"
            }
        case "耗电与动作":
            suggestion = "可在「设置 → 陪伴」将动画帧率调整为 15 帧以降低前台绘制功耗。"
        case "设备同步":
            if !app.sync.paired {
                suggestion = "在电脑打开「设备同步」，使用手机扫码或输入 8 位配对码连接。"
            } else if !app.sync.conflicts.isEmpty {
                suggestion = "在「设备同步」查看冲突项并选择保留手机或电脑的版本。"
            } else {
                suggestion = "核对两端同时开启的同步范围，在「设备同步」点「立即同步」。"
            }
        case "资源与立绘":
            suggestion = "在「资源包」核对已安装的 v4 角色包和集合包版本，确认未卸载所需依赖。"
        default:
            suggestion = "记录触发问题的具体操作步骤与时间，结合近期脱敏错误核对。"
        }

        var lines: [String] = [
            "Desket Pocket \(ver) (\(build)) · \(osVer)",
            "角色：\(app.current == nil ? "待启动" : "运行中") · 已安装 \(app.characters.count) 个角色 / \(app.packages.filter(\.isCollection).count) 个集合",
            "在线对话：\(app.service.enabled ? "开启" : "关闭") · 流式：\(app.service.streaming ? "开启" : "关闭")",
            "迷你陪伴：\(miniEnabled ? (miniHidden ? "已隐藏" : "开启") : "关闭") · 小组件共享：\(widgetSharing ? "开启" : "关闭")",
            "设备同步：\(app.sync.paired ? "已配对" : "待配对") · 冲突 \(app.sync.conflicts.count) 项 · 核对 \(app.sync.syncAttempts) 次（失败 \(app.sync.syncFailures) 次）",
            "动画帧率：\(fps) FPS",
            "建议：\(suggestion)",
        ]
        if !app.recentIssues.isEmpty {
            lines.append("本次运行近期问题：")
            lines.append(contentsOf: app.recentIssues)
        }
        return lines.joined(separator: "\n")
    }
}
