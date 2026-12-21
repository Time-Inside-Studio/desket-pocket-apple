import SwiftUI
#if os(iOS)
    import CoreImage
    import CoreImage.CIFilterBuiltins
    import UIKit
#endif

struct SyncPage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var draftScopes: Set<String> = []
    @State private var draftAuto = false
    @State private var expandedPeer: String?
    @State private var pinInput = ""
    @State private var inviteInput = ""
    @State private var endpointInput = ""
    @State private var sharedKeyInput = ""
    @State private var receivingScopes: Set<String> = ["messages", "care"]
    @State private var adding = false
    @State private var showScanner = false
    @State private var showAdvanced = false
    @State private var manualKind: SyncScopeKind = .preferences
    @State private var confirmUnpair = false
    @State private var confirmPushKind: SyncScopeKind?
    @State private var confirmShareKey = false

    private var sync: SyncManager { app.sync }
    private var isDirty: Bool { draftScopes != sync.scopes || draftAuto != sync.automatic }

    var body: some View {
        List {
            receivingSection
            if !app.receiver.active {
                if sync.paired && !sync.needsReview {
                    Section("信任设备") {
                        ForEach(sync.devices, id: \.self) { id in
                            Button {
                                sync.selectDevice(id, app: app)
                            } label: {
                                Label(sync.coordinator.store.label(id), systemImage: sync.selection == id ? "checkmark.circle.fill" : "circle")
                            }
                        }
                        Button(adding ? "取消添加" : "添加设备") { adding.toggle() }
                    }
                    .disabled(sync.running || isDirty || sync.pendingID != nil || sync.preview != nil)
                }
                headerSection
                if !sync.message.isEmpty {
                    Section {
                        Label(sync.message, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let preview = sync.preview {
                    previewSection(preview)
                }
                if sync.pendingID != nil {
                    pendingSection
                }
                if sync.paired && !sync.conflicts.isEmpty {
                    conflictSections
                }
                if sync.paired && !adding {
                    scopesSection
                    if !sync.needsReview {
                        advancedSection
                    }
                    Section {
                        Button("解除所选设备配对", systemImage: "link.badge.plus", role: .destructive) {
                            confirmUnpair = true
                        }
                        .disabled(sync.running)
                    }
                } else {
                    unpairedAdvancedSection
                }
            }
        }
        .grouped()
        .onAppear {
            sync.reloadFromStore()
            draftScopes = sync.scopes
            draftAuto = sync.automatic
            endpointInput = sync.address
            if !app.receiver.active && !sync.paired && scenePhase == .active { sync.startDiscovery() }
        }
        .onDisappear { sync.stopDiscovery() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !app.receiver.active && !sync.paired {
                sync.startDiscovery()
            } else {
                sync.stopDiscovery()
            }
        }
        .onChange(of: adding) { _, active in
            if active { sync.startDiscovery() } else { sync.stopDiscovery() }
        }
        .onChange(of: sync.selection) { _, _ in
            adding = false
            draftScopes = sync.scopes
            draftAuto = sync.automatic
            endpointInput = sync.address
            sharedKeyInput = ""
            inviteInput = ""
        }
        .onChange(of: sync.paired) { _, isPaired in
            draftScopes = sync.scopes
            draftAuto = sync.automatic
            endpointInput = sync.address
            if isPaired { sync.stopDiscovery() } else { sync.startDiscovery() }
        }
        #if os(iOS)
            .fullScreenCover(isPresented: $showScanner) {
                BoundCodeScannerSheet { invite in
                    Task { await sync.pair(invite: invite, app: app) }
                }
            }
        #endif
        .confirmationDialog("解除配对？", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("解除配对", role: .destructive) { sync.forget(app: app) }
        } message: {
            Text("本机会移除所选设备的配对信息，并保留角色和聊天记录。")
        }
        .confirmationDialog(
            "发送到对方设备？",
            isPresented: Binding(get: { confirmPushKind != nil }, set: { if !$0 { confirmPushKind = nil } }),
            titleVisibility: .visible,
            presenting: confirmPushKind
        ) { kind in
            Button("发送「\(kind.label)」到对方设备") {
                Task { await sync.pushManual(kind: kind, app: app) }
            }
        } message: { kind in
            Text("对方手动确认后才会替换「\(kind.label)」。")
        }
        .confirmationDialog("使用新密钥？", isPresented: $confirmShareKey, titleVisibility: .visible) {
            Button("确认保存到两台设备") {
                let key = sharedKeyInput
                sharedKeyInput = ""
                Task { await sync.shareCredentials(apiKey: key, app: app) }
            }
        } message: {
            Text("新密钥将立即保存到本机 Keychain，并在电脑端确认后更新电脑上的同地址服务密钥。")
        }
    }

    @ViewBuilder private var receivingSection: some View {
        let receiver = app.receiver
        Section("接收其他设备") {
            if !receiver.status.isEmpty { Text(receiver.status) }
            if receiver.active {
                if !receiver.preview.isEmpty {
                    Text(receiver.preview)
                    Button("确认替换") { receiver.decide(true) }
                    Button("保留本机") { receiver.decide(false) }
                }
                if !receiver.invitation.isEmpty {
                    #if os(iOS)
                        if let image = invitationCode(receiver.invitation) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(height: 228)
                        }
                    #endif
                    Text(receiver.invitation).font(.caption).textSelection(.enabled)
                }
                Button("停止接收") { receiver.stop() }
            } else {
                DisclosureGroup("选择接收范围") {
                    Text("在前台与对方双向同步当前角色。")
                    ForEach(SyncScopeKind.allCases.filter { $0 != .credentials }) { kind in
                        Toggle(kind.label, isOn: Binding(get: { receivingScopes.contains(kind.rawValue) }, set: { value in
                            if value { receivingScopes.insert(kind.rawValue) } else { receivingScopes.remove(kind.rawValue) }
                        }))
                    }
                    ForEach(receiver.devices, id: \.self) { id in
                        Button("接收 " + id) { receiver.start(id, scopes: receivingScopes, app: app) }
                            .disabled(receivingScopes.isEmpty || sync.running)
                        Button("解除配对 " + id, role: .destructive) { receiver.forget(id) }
                    }
                    Button("邀请新设备") { receiver.start(nil, scopes: receivingScopes, app: app) }
                        .disabled(receivingScopes.isEmpty || sync.running)
                }
                .disabled(app.busy || sync.running || sync.pendingID != nil || sync.preview != nil || isDirty)
            }
        }
    }

    #if os(iOS)
        private func invitationCode(_ invite: String) -> UIImage? {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(invite.utf8)
            guard let output = filter.outputImage,
                  let code = CIContext().createCGImage(output, from: output.extent) else { return nil }
            return UIImage(cgImage: code)
        }
    #endif

    @ViewBuilder private var headerSection: some View {
        if sync.paired && sync.needsReview {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("确认同步范围", systemImage: "checkmark.shield.fill")
                        .font(.headline)
                        .foregroundStyle(.indigo)
                    Text("已连接对方设备。请在下方选择需要同步的内容与自动同步选项，然后点击「完成配对」。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else if sync.paired && !adding {
            Section("当前设备") {
                HStack(spacing: 12) {
                    Image(systemName: "desktopcomputer")
                        .font(.title2)
                        .foregroundStyle(.indigo)
                        .frame(width: 40, height: 40)
                        .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(sync.address)
                            .font(.subheadline.weight(.semibold))
                        Text(sync.running ? "正在同步…" : (sync.lastSync.isEmpty ? "等待第一次同步" : sync.lastSync))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !sync.lastNetwork.isEmpty {
                        Text(sync.lastNetwork)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.secondary.opacity(0.14), in: Capsule())
                    }
                }
                Button {
                    Task { await sync.syncNow(manual: true, app: app) }
                } label: {
                    HStack {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if sync.running { ProgressView() }
                    }
                }
                .disabled(sync.running || sync.preview != nil || sync.pendingID != nil)
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.title2)
                            .foregroundStyle(.indigo)
                            .frame(width: 44, height: 44)
                            .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("连接 Desket 或 Pocket")
                                .font(.headline)
                            Text("两台设备连接同一 Wi-Fi 后，在电脑上开启同步，或在另一台 Pocket 上选择「接收其他设备 → 邀请新设备」。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    #if os(iOS)
                        Button {
                            showScanner = true
                        } label: {
                            Label("扫码连接设备", systemImage: "camera.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(sync.running)
                    #endif
                }
                .padding(.vertical, 6)
            } header: {
                Text("连接其他设备")
            }

            Section("附近的电脑") {
                if sync.discoveredPeers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在查找局域网内的电脑…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(sync.discoveredPeers) { peer in
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                withAnimation(.snappy) {
                                    expandedPeer = expandedPeer == peer.id ? nil : peer.id
                                    pinInput = ""
                                }
                            } label: {
                                HStack {
                                    Label("附近的电脑 · \(peer.shortFingerprint)", systemImage: "desktopcomputer")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Image(systemName: expandedPeer == peer.id ? "chevron.up" : "chevron.down")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            if expandedPeer == peer.id {
                                Text("请核对电脑端显示的证书指纹前缀「\(peer.shortFingerprint)」，再输入 8 位配对码。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack {
                                    SecureField("8 位配对码", text: $pinInput)
                                        #if os(iOS)
                                            .keyboardType(.numberPad)
                                        #endif
                                    Button("配对") {
                                        let pin = pinInput
                                        Task { await sync.pair(address: peer.address, fingerprint: peer.fingerprint, pin: pin, app: app) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(pinInput.count != 8 || sync.running)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func previewSection(_ preview: SyncPreview) -> some View {
        Section("使用对方设备上的「\(preview.scope.kind.label)」？") {
            Text(preview.summary)
                .font(.subheadline)
                .textSelection(.enabled)
            HStack(spacing: 12) {
                Button("确认替换") {
                    Task { await sync.applyPreview(app: app) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sync.running)
                Button("取消") {
                    sync.preview = nil
                }
                .buttonStyle(.bordered)
                .disabled(sync.running)
            }
        }
    }

    private var pendingSection: some View {
        Section("等待对方确认") {
            Text("请在对方设备的「设备同步」窗口确认本次写入请求。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("查看结果") {
                    Task { await sync.pollPending(app: app) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sync.running)
                Button("撤回", role: .destructive) {
                    Task { await sync.cancelPending() }
                }
                .buttonStyle(.bordered)
                .disabled(sync.running)
            }
        }
    }

    @ViewBuilder private var conflictSections: some View {
        ForEach(Array(sync.conflicts).sorted { $0.rawValue < $1.rawValue }) { kind in
            Section("\(kind.label) · 保留哪一份？") {
                if kind != .model, let pack = app.current {
                    Text("当前角色：\(pack.name) (\(pack.version))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if kind == .worldbook {
                    Text("个人世界书以整份为单位替换，请先核对对方内容。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    Button("查看对方内容") {
                        Task { await sync.pullPreview(kind: kind, app: app) }
                    }
                    .buttonStyle(.bordered)
                    Button("保留手机内容") {
                        confirmPushKind = kind
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(sync.running)
            }
        }
    }

    private var scopesSection: some View {
        Section {
            Toggle("自动同步", isOn: $draftAuto)
            ForEach(SyncScopeKind.allCases) { kind in
                Toggle(isOn: Binding(
                    get: { draftScopes.contains(kind.rawValue) },
                    set: { on in
                        if on { draftScopes.insert(kind.rawValue) } else { draftScopes.remove(kind.rawValue) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.label)
                        Text(kind.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 12) {
                Button(sync.needsReview ? "完成配对" : "保存设置") {
                    sync.saveOptions(scopes: draftScopes, automatic: draftAuto, app: app)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!sync.needsReview && !isDirty)
                if isDirty {
                    Button("重置") {
                        draftScopes = sync.scopes
                        draftAuto = sync.automatic
                    }
                    .buttonStyle(.bordered)
                }
            }
        } header: {
            Text("同步设置")
        } footer: {
            Text("两端分别授权，仅同步双方同时开启的项目。后台自动同步受 iOS 系统调度影响，回到前台时会自动补核对。")
        }
    }

    @ViewBuilder private var advancedSection: some View {
        Section {
            DisclosureGroup(showAdvanced ? "收起高级设置" : "高级设置", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("连接方式：\(sync.lastNetwork.isEmpty ? "自动选路" : sync.lastNetwork)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.2:39761", text: $endpointInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                    Button("验证并保存地址") {
                        Task { await sync.verifyEndpoint(endpointInput, app: app) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(endpointInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.running)
                }
                .padding(.vertical, 4)

                if sync.scopes.contains("credentials") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("共享新模型密钥")
                            .font(.subheadline.weight(.medium))
                        if app.service.base.hasPrefix("https://") {
                            Text("服务：\(app.service.base)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            SecureField("输入新的 API Key", text: $sharedKeyInput)
                            Button("保存到两台设备") { confirmShareKey = true }
                                .buttonStyle(.bordered)
                                .disabled(sharedKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.running)
                        } else {
                            Text("请先在「链接与模型」保存 HTTPS 服务地址。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                let manualOptions = SyncScopeKind.threeWayScopes.filter { sync.scopes.contains($0.rawValue) }
                if !manualOptions.isEmpty && sync.conflicts.isEmpty && sync.preview == nil && sync.pendingID == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("手动替换单项数据")
                            .font(.subheadline.weight(.medium))
                        Picker("类别", selection: $manualKind) {
                            ForEach(manualOptions) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        HStack(spacing: 10) {
                            Button("预览对方内容") {
                                Task { await sync.pullPreview(kind: manualKind, app: app) }
                            }
                            .buttonStyle(.bordered)
                            Button("发送手机内容") {
                                confirmPushKind = manualKind
                            }
                            .buttonStyle(.bordered)
                        }
                        .disabled(sync.running)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var unpairedAdvancedSection: some View {
        Section {
            DisclosureGroup(showAdvanced ? "收起其他配对方式" : "其他配对方式（文本邀请）", isExpanded: $showAdvanced) {
                SecureField("粘贴完整配对邀请", text: $inviteInput)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                Button("使用邀请配对") {
                    let raw = inviteInput
                    inviteInput = ""
                    Task { await sync.pair(invite: raw, app: app) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(inviteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.running)
            }
        }
    }
}
