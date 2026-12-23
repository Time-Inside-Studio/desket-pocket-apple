import SwiftUI
import UniformTypeIdentifiers

private extension SignatureStatus {
    var title: LocalizedStringKey {
        switch self {
        case .verified: "签名已验证"
        case .signed: "已签名，发布者待确认"
        case .missingKey: "已附签名，需要公钥核验"
        case .unsigned: "未签名"
        case .invalid: "签名失效或已撤销"
        }
    }
    var symbol: String {
        switch self {
        case .verified: "checkmark.shield.fill"
        case .signed, .missingKey: "shield.lefthalf.filled"
        case .unsigned: "questionmark.shield"
        case .invalid: "exclamationmark.shield.fill"
        }
    }
    var color: Color {
        switch self {
        case .verified: .green
        case .signed, .missingKey: .orange
        case .unsigned: .secondary
        case .invalid: .red
        }
    }
}

struct SignatureBadge: View {
    let status: SignatureStatus
    var body: some View {
        Label(status.title, systemImage: status.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(status.color)
    }
}

private struct PublisherFingerprint: View {
    let key: PublisherKey
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("公钥指纹（SHA-256）").font(.caption).foregroundStyle(.secondary)
            Text(key.fingerprint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PackageReview: View {
    @Environment(Pocket.self) private var app
    let item: PackageLibrary.Preview
    @State private var reviewing = false
    @State private var acknowledged = false
    @State private var choosingKey = false

    var body: some View {
        NavigationStack {
            Form {
                if app.busy { Section { ProgressView("正在处理资源包") } }
                Section("请核对来源与版本") {
                    LabeledContent("名称", value: item.pack.name)
                    LabeledContent("类型") {
                        if item.pack.isCollection { Text("集合包") } else { Text("角色包") }
                    }
                    LabeledContent("版本", value: item.pack.version)
                    LabeledContent("发布者声明", value: item.pack.outer.string("publisherId"))
                    LabeledContent("内容文件", value: String(item.count))
                    SignatureBadge(status: item.trust.status)
                    if let id = item.trust.keyID { LabeledContent("密钥 ID", value: id) }
                    if let key = item.trust.key { PublisherFingerprint(key: key) }
                    Label("文件摘要与索引校验通过", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if reviewing {
                    Section {
                        if item.trust.status == .signed {
                            Text("请通过独立渠道核对公钥指纹。确认后，本机会持续信任此发布者用这把密钥签名的资源包。冒名发布可能带来恶意内容，后果由你承担")
                        } else {
                            Text("无法核实作者身份，文件可能来自冒名者或被篡改。确认仅对本次安装生效，后果由你承担")
                        }
                        Toggle("我已了解风险并信任此来源", isOn: $acknowledged)
                    } header: {
                        if item.trust.status == .signed { Text("信任此发布者并安装？") }
                        else { Text("确定信任并安装未签名的包？") }
                    }
                }
                if let failure = app.failure {
                    Section { Text(failure).foregroundStyle(.red) }
                }
            }
            .navigationTitle("安装资源包").compactTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        switch item.trust.status {
                        case .missingKey: choosingKey = true
                        case .verified: app.install(item)
                        case .signed, .unsigned:
                            if reviewing { app.install(item, confirmed: acknowledged) }
                            else { reviewing = true }
                        case .invalid: break
                        }
                    } label: {
                        if item.trust.status == .missingKey { Text("选择公钥 JSON") }
                        else if reviewing && item.trust.status == .signed { Text("信任并安装") }
                        else if reviewing { Text("仅安装这一次") }
                        else { Text("确认安装") }
                    }
                    .disabled(app.busy || item.trust.status == .invalid || (reviewing && !acknowledged))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { item.discard(); app.preview = nil; app.failure = nil }
                        .disabled(app.busy)
                }
            }
            .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.json, .data]) { result in
                switch result {
                case .success(let url): app.importPublisher(url, previewToken: item.token)
                case .failure(let error): app.failure = error.localizedDescription
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct PublisherReview: View {
    @Environment(Pocket.self) private var app
    let key: PublisherKey
    @State private var acknowledged = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("发布者声明", value: key.publisherID)
                    LabeledContent("密钥 ID", value: key.keyID)
                    PublisherFingerprint(key: key)
                }
                Section {
                    Text("请通过独立渠道核对公钥指纹。确认后，本机会持续信任此发布者用这把密钥签名的资源包。冒名发布可能带来恶意内容，后果由你承担")
                    Toggle("我已了解风险并信任此来源", isOn: $acknowledged)
                }
                if let failure = app.failure { Section { Text(failure).foregroundStyle(.red) } }
            }
            .navigationTitle("确认信任").compactTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { app.publisherPreview = nil; app.failure = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认信任") { app.trustPublisher(key) }.disabled(!acknowledged || app.busy)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}
