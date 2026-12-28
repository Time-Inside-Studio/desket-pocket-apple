import SwiftUI
import UniformTypeIdentifiers

struct ChatFileSection: View {
    @Environment(Pocket.self) private var app
    let source: ChatFiles
    @State private var urls: [URL] = []
    @State private var choosing = false
    @State private var pending: (String, Int)?
    @State private var task: Task<Void, Never>?
    @State private var failed = false
    @State private var imported = false

    var body: some View {
        Section {
            HStack {
                Button("TXT") { export(.txt) }
                Button("PNG") { export(.png) }
            }.buttonStyle(.bordered)
            HStack {
                Button("导出 JSON") { export(.json) }
                Button("导入 JSON") { choosing = true }
            }.buttonStyle(.bordered)
            if task != nil { ProgressView("正在处理…") }
            if !urls.isEmpty {
                ShareLink(items: urls) { Label("分享或存储文件", systemImage: "square.and.arrow.up") }
            }
            if imported { Text("已导入为独立会话") }
            if failed { Text("操作失败，请检查是否有可导出的文字、文件大小、角色和存储权限后重试").foregroundStyle(.secondary) }
        } header: { Text("导出当前会话") }
          footer: { Text("PNG 会自动分页，请在文件准备好后选择分享或存储。JSON 包含当前角色全部单聊文字（最多 8 MiB），文件均为明文，请妥善保管") }
        .disabled(task != nil)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            failed = false
            imported = false
            task = Task {
                defer { task = nil }
                do {
                    let preview = try await Task.detached { [source] in try source.preview(url) }.value
                    if !Task.isCancelled { pending = preview }
                } catch { failed = true }
            }
        }
        .alert("导入 JSON", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("导入 JSON") {
                guard app.current?.identity == source.owner else { failed = true; return }
                task = Task {
                    defer { task = nil }
                    imported = await app.importChats(item.0, owner: source.owner)
                    failed = !imported
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(String(format: String(localized: "将新建 %@ 个独立会话，保留已有记录。重复导入会创建副本，请仅导入可信文件"), String(item.1)))
        }
        .onDisappear { task?.cancel(); clean(urls); urls = [] }
    }

    private func clean(_ files: [URL]) {
        if let first = files.first { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
    }

    private func export(_ format: ChatFiles.Format) {
        guard task == nil else { return }
        clean(urls)
        imported = false
        urls = []
        failed = false
        task = Task {
            defer { task = nil }
            let worker = Task.detached { [source] in try source.prepare(format) }
            do {
                let files = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if Task.isCancelled { clean(files) } else { urls = files }
            } catch { failed = !Task.isCancelled }
        }
    }
}
