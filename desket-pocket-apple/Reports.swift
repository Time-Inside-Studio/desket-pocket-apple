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
                        Text("其中 \(incomplete) 次请求缺少服务返回的完整 Token 用量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if hasUnsaved {
                        Label("部分请求暂存于内存，请检查存储空间", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                HStack(spacing: 4) {
                    Text("本机用量总览")
                    InfoTip(
                        title: "本机用量总览",
                        detail: "仅记录服务域名、模型名、功能类别、耗时与字符/Token 统计，不保存对话原文或访问密钥"
                    )
                }
            } footer: {
                Text("仅统计耗时与 Token 用量，不保存对话或密钥")
            }

            ForEach(groupedByProvider, id: \.provider) { group in
                Section("\(group.provider) — \(totalTokens(group.items).formatted()) Token") {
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
                                    .foregroundStyle(.tint)
                            }
                            Text(
                                "输入 \(sum(items, \.input).formatted()) / 输出 \(sum(items, \.output).formatted())，\(items.count) 次，均耗时 \(averageMs(items)) ms"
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
                            Text("\(row.model) / \(row.provider) / \(row.durationMs) ms")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            let date = Date(timeIntervalSince1970: Double(row.time) / 1000)
                            Text(
                                "\(date.formatted(date: .abbreviated, time: .shortened))，输入 \(row.inputLength) 字 / 输出 \(row.outputLength) 字，↑ \(row.input.map { $0.formatted() } ?? "—") ↓ \(row.output.map { $0.formatted() } ?? "—")"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } else {
                Section {
                    ContentUnavailableView("暂无模型请求记录", systemImage: "chart.bar", description: Text("发起在线聊天或测试后显示统计"))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .grouped()
        .onAppear { reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("刷新", systemImage: "arrow.clockwise") { reload() }
                    .help("刷新")
                    .accessibilityLabel("刷新")
            }
            if !records.isEmpty {
                ToolbarItem(placement: .secondaryAction) {
                    Button("清空记录", systemImage: "trash", role: .destructive) { confirmClear = true }
                        .help("清空记录")
                        .accessibilityLabel("清空记录")
                }
            }
        }
        .confirmationDialog("清空所有本机使用统计？", isPresented: $confirmClear, titleVisibility: .visible) {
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
    @AppStorage("motionFPS") private var fps = 24
    @State private var redact = true
    @State private var copied = false
    @State private var exportURL: URL?

    private var logContent: String {
        let ver = AppVersionInfo.shortVersion
        let build = AppVersionInfo.buildNumber
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let serviceURL = app.service.base.isEmpty
            ? "未配置"
            : (redact ? "https://[已隐藏]" : app.service.base)
        let syncAddr = app.sync.address.isEmpty
            ? "无"
            : (redact ? "[已隐藏]" : app.sync.address)
        let jsonl = DiagnosticLogger.shared.exportJSONL(redact: redact)

        var lines: [String] = [
            "Desket Pocket Diagnostics (desket-diagnostics v\(DiagnosticLogger.schemaVersion))",
            "app=\(ver) (\(build))",
            "os=\(osVer)",
            "redacted=\(redact)",
            "characters=\(app.characters.count) collections=\(app.packages.filter(\.isCollection).count) active=\(app.current != nil)",
            "chat_enabled=\(app.service.enabled) streaming=\(app.service.streaming) service=\(serviceURL)",
            "mini=\(miniEnabled ? (miniHidden ? "hidden" : "on") : "off") widget=on",
            "fps=\(fps)",
            "sync_group=\(app.hasSyncGroup) online=\(app.syncOnlineCount)/\(app.syncTotalCount) endpoint=\(syncAddr) conflicts=\(app.sync.conflicts.count)",
            "sync_attempts=\(app.sync.syncAttempts) sync_failures=\(app.sync.syncFailures)",
            "logger_events=\(DiagnosticLogger.shared.totalCount) errors=\(DiagnosticLogger.shared.errorCount) warns=\(DiagnosticLogger.shared.warnCount) disk_bytes=\(DiagnosticLogger.shared.diskUsageBytes())",
        ]
        if !app.sync.message.isEmpty {
            lines.append("sync_message=\(redact ? "[已隐藏]" : app.sync.message)")
        }
        lines.append("")
        lines.append("events.jsonl (\(DiagnosticLogger.shared.totalCount)):")
        if jsonl.isEmpty {
            lines.append("(无日志记录)")
        } else {
            lines.append(jsonl)
        }
        return lines.joined(separator: "\n")
    }

    private func writeTempLog() -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "desket-pocket-\(formatter.string(from: Date())).jsonl"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try DiagnosticLogger.shared.exportJSONL(redact: redact).appending("\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("隐藏隐私信息（推荐）", isOn: $redact)
                LabeledContent("应用版本", value: "\(AppVersionInfo.shortVersion) (\(AppVersionInfo.buildNumber))")
                LabeledContent("日志格式", value: "desket-diagnostics v\(DiagnosticLogger.schemaVersion)")
                LabeledContent("结构化事件", value: "\(DiagnosticLogger.shared.totalCount) 条（错误 \(DiagnosticLogger.shared.errorCount) / 警告 \(DiagnosticLogger.shared.warnCount)）")
                LabeledContent("本地日志体积", value: ByteCountFormatter.string(fromByteCount: DiagnosticLogger.shared.diskUsageBytes(), countStyle: .file))
                LabeledContent("历史运行", value: "\(DiagnosticLogger.shared.historyRuns) 次")
                LabeledContent("最近错误", value: DiagnosticLogger.shared.latestErrorSummary ?? "无")
                if let failure = DiagnosticLogger.shared.lastWriteFailure {
                    LabeledContent("日志写入状态", value: failure)
                        .foregroundStyle(.red)
                }
                LabeledContent("同步状态", value: app.hasSyncGroup ? (app.syncRealtime || app.syncOnlineCount > 0 ? "已连接" : "未连接") : "未配置")
            } header: {
                Text("导出日志与诊断")
            } footer: {
                Text(redact ? "已按字段白名单隐藏服务地址、设备地址、密钥与聊天内容" : "未开启脱敏，将包含服务地址、设备地址与原始错误信息，但仍不含访问密钥和聊天记录")
            }

            Section {
                if let url = exportURL {
                    ShareLink(item: url) {
                        Label("导出日志文件", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.themeProminent)
                } else {
                    Button("生成日志文件", systemImage: "doc.badge.arrow.up") {
                        exportURL = writeTempLog()
                    }
                    .buttonStyle(.themeProminent)
                }

                Button(copied ? "已复制日志" : "复制日志", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    #if os(iOS)
                        UIPasteboard.general.string = logContent
                    #endif
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }

                if !app.recentIssues.isEmpty {
                    Button("清空本次记录", systemImage: "trash", role: .destructive) {
                        app.clearRecentIssues()
                        exportURL = writeTempLog()
                    }
                }
            }

            Section("日志预览") {
                Text(logContent)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .onAppear { exportURL = writeTempLog() }
        .onChange(of: redact) { exportURL = writeTempLog() }
    }
}
