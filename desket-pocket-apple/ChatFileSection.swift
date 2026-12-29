import SwiftUI
import Photos
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit

private struct ShareChatFiles: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: files, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

private func cleanTempFiles(_ files: [URL]) {
    if let first = files.first {
        try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
    }
}

private func copyPlainText(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

struct ChatShareSheet: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeAccent) private var themeAccent
    let source: ChatFiles
    let sessionTitle: String

    @State private var format: ChatFiles.Format = .png
    @State private var urls: [URL] = []
    @State private var directory = false
    @State private var sharing = false
    @State private var task: Task<Void, Never>?
    @State private var statusMessage: LocalizedStringKey?
    @State private var isError = false

    private let failed: LocalizedStringKey = "未能生成分享内容，请确认会话内已有消息并检查存储权限"
    private enum Destination { case files, share, album, clipboard }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !sessionTitle.isEmpty {
                        Text(sessionTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 12) {
                        formatCard(
                            value: .png,
                            icon: "photo",
                            title: "聊天长图",
                            detail: "生成对话图片，超长自动分页"
                        )
                        formatCard(
                            value: .txt,
                            icon: "doc.text",
                            title: "文字记录",
                            detail: "按时间整理文字，方便阅读与摘录"
                        )
                    }

                    VStack(spacing: 10) {
                        Button {
                            export(format, .share)
                        } label: {
                            Label(
                                format == .png ? "分享图片" : "分享文字",
                                systemImage: "square.and.arrow.up"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(task != nil)

                        if format == .png {
                            Button {
                                export(.png, .album)
                            } label: {
                                Label("保存到相册", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(task != nil)

                            Button {
                                directory = true
                            } label: {
                                Label("保存到文件", systemImage: "folder")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(task != nil)
                        } else {
                            Button {
                                export(.txt, .clipboard)
                            } label: {
                                Label("复制全文", systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(task != nil)

                            Button {
                                directory = true
                            } label: {
                                Label("保存到文件", systemImage: "folder")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(task != nil)
                        }
                    }

                    if task != nil {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在处理…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : themeAccent)
                    }

                    Text("仅包含当前会话的聊天内容，不含个人设置与密钥")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("分享对话")
            .compactTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(task != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        #if !os(macOS)
        .sheet(isPresented: $sharing, onDismiss: { cleanTempFiles(urls); urls = [] }) {
            ShareChatFiles(files: urls)
        }
        #endif
        .fileImporter(isPresented: $directory, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            export(format, .files, folder: folder)
        }
        .onDisappear {
            task?.cancel()
            if !sharing {
                cleanTempFiles(urls)
                urls = []
            }
        }
    }

    private func formatCard(
        value: ChatFiles.Format,
        icon: String,
        title: LocalizedStringKey,
        detail: LocalizedStringKey
    ) -> some View {
        let selected = format == value
        return Button {
            format = value
            statusMessage = nil
            isError = false
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.headline)
                        .foregroundStyle(selected ? themeAccent : .secondary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(themeAccent)
                    }
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? themeAccent.opacity(0.10) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? themeAccent : Color.secondary.opacity(0.22), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(task != nil)
    }

    private func export(_ chosen: ChatFiles.Format, _ destination: Destination, folder: URL? = nil) {
        guard task == nil else { return }
        cleanTempFiles(urls)
        urls = []
        statusMessage = nil
        isError = false
        task = Task {
            defer { task = nil }
            if destination == .clipboard {
                do {
                    let text = try await Task.detached { [source] in try source.plainText() }.value
                    guard !Task.isCancelled, app.current?.identity == source.owner else { return }
                    copyPlainText(text)
                    statusMessage = "已复制到剪贴板"
                } catch {
                    if !Task.isCancelled {
                        statusMessage = failed
                        isError = true
                    }
                }
                return
            }
            if destination == .album {
                let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard access == .authorized || access == .limited else {
                    statusMessage = "未获得相册权限，可改用「保存到文件」"
                    isError = true
                    return
                }
            }
            do {
                let files = try await Task.detached { [source] in try source.prepare(chosen) }.value
                defer { if urls != files { cleanTempFiles(files) } }
                guard !Task.isCancelled, app.current?.identity == source.owner else { return }
                switch destination {
                case .share:
                    urls = files
                    #if os(macOS)
                    guard let view = NSApp.keyWindow?.contentView else {
                        statusMessage = failed
                        isError = true
                        return
                    }
                    NSSharingServicePicker(items: files).show(relativeTo: .zero, of: view, preferredEdge: .minY)
                    #else
                    sharing = true
                    #endif
                case .album:
                    try await PHPhotoLibrary.shared().performChanges {
                        for file in files {
                            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil)
                        }
                    }
                    statusMessage = "已保存到相册"
                case .files:
                    guard let folder else { return }
                    try await Task.detached {
                        let access = folder.startAccessingSecurityScopedResource()
                        defer { if access { folder.stopAccessingSecurityScopedResource() } }
                        let tag = String(UUID().uuidString.prefix(8))
                        for file in files {
                            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(tag + "-" + file.lastPathComponent))
                        }
                    }.value
                    statusMessage = "已保存"
                case .clipboard:
                    break
                }
            } catch {
                if !Task.isCancelled {
                    statusMessage = failed
                    isError = true
                }
            }
        }
    }
}

struct ChatFileSection: View {
    @Environment(Pocket.self) private var app
    let source: ChatFiles
    @State private var menu = false
    @State private var pendingFormat: ChatFiles.Format?
    @State private var selectedIDs: Set<String> = []
    @State private var urls: [URL] = []
    @State private var choosing = false
    @State private var directory = false
    @State private var sharing = false
    @State private var pending: (String, Int, Bool)?
    @State private var task: Task<Void, Never>?
    @State private var message: LocalizedStringKey?
    private let failed: LocalizedStringKey = "操作未完成，请确认文件与当前角色匹配且未超出大小限制"
    private enum Destination { case files, share }

    private var sessions: [JSON] { app.view.rows("sessions") }
    private var exportableIDs: [String] {
        sessions.filter { Int($0.number("messageCount")) > 0 }.map { $0.string("id") }
    }

    var body: some View {
        Button {
            selectedIDs = Set(exportableIDs)
            menu = true
            message = nil
        } label: {
            HStack {
                Label("导入与导出", systemImage: "arrow.up.arrow.down")
                Spacer()
                if task != nil {
                    ProgressView()
                } else if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(task != nil)
        .sheet(isPresented: $menu) {
            NavigationStack {
                List {
                    Section {
                        NavigationLink {
                            sessionExportPicker
                        } label: {
                            Label("导出聊天记录", systemImage: "square.and.arrow.up")
                        }
                        .disabled(exportableIDs.isEmpty)

                        Button {
                            menu = false
                            pendingFormat = .json
                            choosing = true
                        } label: {
                            Label("导入聊天记录", systemImage: "square.and.arrow.down")
                        }
                    } header: {
                        Text("聊天记录迁移")
                    } footer: {
                        Text("自由勾选多个会话导出；导入时会生成新的独立会话，不会覆盖现有记录")
                    }

                    Section {
                        NavigationLink {
                            backupDestinationView
                        } label: {
                            Label("创建备份", systemImage: "externaldrive.badge.plus")
                        }
                        Button {
                            menu = false
                            pendingFormat = .backup
                            choosing = true
                        } label: {
                            Label("恢复备份", systemImage: "arrow.counterclockwise")
                        }
                    } header: {
                        Text("角色完整备份")
                    } footer: {
                        Text("打包备份全部会话、长期记忆、重要日程、衣柜搭配与相处设定；恢复时会替换当前角色本机数据。导出文件未加密，请妥善保管")
                    }
                }
                .navigationTitle("导入与导出")
                .compactTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { menu = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        #if !os(macOS)
        .sheet(isPresented: $sharing, onDismiss: { cleanTempFiles(urls); urls = [] }) {
            ShareChatFiles(files: urls)
        }
        #endif
        .fileImporter(isPresented: $directory, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result, let format = pendingFormat else { return }
            export(format, .files, folder: folder, sessionIDs: format == .json ? selectedIDs : nil)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: pendingFormat == .backup ? [.data, .json] : [.json]) { result in
            guard case .success(let url) = result else { return }
            let isBackup = pendingFormat == .backup
            task = Task {
                defer { task = nil }
                do {
                    let preview = try await Task.detached { [source] in try source.preview(url, backup: isBackup) }.value
                    if !Task.isCancelled { pending = (preview.0, preview.1, isBackup) }
                } catch { message = failed }
            }
        }
        .alert("恢复或导入", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button(item.2 ? "恢复备份" : "导入聊天记录") {
                guard app.current?.identity == source.owner else { message = failed; return }
                task = Task {
                    defer { task = nil }
                    message = item.2
                        ? (await app.restoreRoleBackup(item.0, owner: source.owner) ? "已恢复角色备份" : failed)
                        : (await app.importChats(item.0, owner: source.owner) ? "已导入为独立会话" : failed)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            if item.2 {
                Text(String(format: String(localized: "将替换当前角色的全部会话、记忆、重要日程与相处设定（共 %@ 个会话），本机现有数据会被覆盖，请确认文件来源可信"), String(item.1)))
            } else {
                Text(String(format: String(localized: "将导入 %@ 个独立会话，不会覆盖现有聊天记录。请仅导入来源可信的文件"), String(item.1)))
            }
        }
        .onDisappear {
            task?.cancel()
            if !sharing {
                cleanTempFiles(urls)
                urls = []
            }
        }
    }

    private var sessionExportPicker: some View {
        let exportableSet = Set(exportableIDs)
        let validSelection = selectedIDs.intersection(exportableSet)
        let allSelected = !exportableIDs.isEmpty && validSelection.count == exportableIDs.count

        return List {
            Section {
                ForEach(sessions.indices, id: \.self) { index in
                    let session = sessions[index]
                    let id = session.string("id")
                    let count = Int(session.number("messageCount"))
                    let selectable = count > 0
                    let checked = validSelection.contains(id)
                    Button {
                        if checked { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(checked ? Color.accentColor : .secondary)
                            Text(session.string("title"))
                                .foregroundStyle(selectable ? .primary : .secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(selectable ? "\(count) 条消息" : "暂无消息")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!selectable)
                }
            } header: {
                HStack {
                    Text("已选 \(validSelection.count) / \(exportableIDs.count) 个会话")
                    Spacer()
                    Button(allSelected ? "取消全选" : "全选") {
                        selectedIDs = allSelected ? [] : exportableSet
                    }
                    .font(.caption.weight(.medium))
                    .disabled(exportableIDs.isEmpty)
                }
            } footer: {
                Text("仅包含对话文字，不含长期记忆与角色设置")
            }

            Section {
                Button {
                    selectedIDs = validSelection
                    pendingFormat = .json
                    menu = false
                    directory = true
                } label: {
                    if validSelection.isEmpty {
                        Label("请选择要导出的会话", systemImage: "folder")
                    } else {
                        Label("保存到文件（\(validSelection.count)）", systemImage: "folder")
                    }
                }
                .disabled(validSelection.isEmpty || task != nil)

                Button {
                    selectedIDs = validSelection
                    export(.json, .share, sessionIDs: validSelection)
                } label: {
                    Label("分享文件", systemImage: "square.and.arrow.up")
                }
                .disabled(validSelection.isEmpty || task != nil)
            }
        }
        .navigationTitle("选择要导出的会话")
        .compactTitle()
        .onAppear {
            if selectedIDs.isEmpty { selectedIDs = exportableSet }
        }
    }

    private var backupDestinationView: some View {
        List {
            Section {
                Button {
                    pendingFormat = .backup
                    menu = false
                    directory = true
                } label: {
                    Label("保存到文件", systemImage: "folder")
                }
                Button {
                    export(.backup, .share)
                } label: {
                    Label("分享文件", systemImage: "square.and.arrow.up")
                }
            } header: {
                Text("选择保存或分享方式")
            } footer: {
                Text("打包备份全部会话、长期记忆、重要日程、衣柜搭配与相处设定；导出文件未加密，请妥善保管")
            }
        }
        .navigationTitle("创建备份")
        .compactTitle()
    }

    private func export(_ format: ChatFiles.Format, _ destination: Destination, folder: URL? = nil, sessionIDs: Set<String>? = nil) {
        guard task == nil else { return }
        menu = false
        cleanTempFiles(urls)
        urls = []
        message = nil
        task = Task {
            defer { task = nil }
            let worker = Task { () throws -> [URL] in
                if format == .backup {
                    guard let raw = await app.roleBackup(owner: source.owner) else { throw PocketError("无法创建备份") }
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    let url = root.appendingPathComponent("role.desketbackup")
                    try Data(raw.utf8).write(to: url)
                    return [url]
                }
                return try source.prepare(format, sessionIDs: sessionIDs)
            }
            do {
                let files = try await worker.value
                defer { if urls != files { cleanTempFiles(files) } }
                guard !Task.isCancelled, app.current?.identity == source.owner else { return }
                switch destination {
                case .share:
                    urls = files
                    #if os(macOS)
                    guard let view = NSApp.keyWindow?.contentView else { message = failed; return }
                    NSSharingServicePicker(items: files).show(relativeTo: .zero, of: view, preferredEdge: .minY)
                    #else
                    sharing = true
                    #endif
                case .files:
                    guard let folder else { return }
                    try await Task.detached {
                        let access = folder.startAccessingSecurityScopedResource()
                        defer { if access { folder.stopAccessingSecurityScopedResource() } }
                        let tag = String(UUID().uuidString.prefix(8))
                        for file in files {
                            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(tag + "-" + file.lastPathComponent))
                        }
                    }.value
                    message = "已导出"
                }
            } catch {
                if !Task.isCancelled { message = failed }
            }
        }
    }
}
