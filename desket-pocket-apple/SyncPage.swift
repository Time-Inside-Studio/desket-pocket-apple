import SwiftUI
#if os(iOS)
    import CoreImage
    import CoreImage.CIFilterBuiltins
    import UIKit
#endif

private func deviceDisplayName(rawLabel: String, platform: String) -> String {
    switch platform {
    case "PC": return "电脑"
    case "iOS": return "iPhone / iPad"
    case "Android": return "Android 手机"
    default:
        if rawLabel.hasPrefix("PC") { return "电脑" }
        if rawLabel.hasPrefix("iOS") { return "iPhone / iPad" }
        if rawLabel.hasPrefix("Android") { return "Android 手机" }
        if rawLabel.contains(":") { return "组内设备" }
        return rawLabel.components(separatedBy: " - ").first?.components(separatedBy: "\u{00B7}").first?.trimmingCharacters(in: .whitespaces) ?? "组内设备"
    }
}

struct SyncPage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var showCode = false
    @State private var showScanner = false
    @State private var mode = PocketNet.mode
    @State private var cellular = PocketNet.cellular
    @State private var relayHost = UserDefaults.standard.string(forKey: "sync.relay") ?? ""
    @State private var pasting = false
    @State private var editingDevice = ""
    @State private var deviceName = ""
    @State private var aliases = UserDefaults.standard.dictionary(forKey: "sync.deviceNames") as? [String: String] ?? [:]

    private func rename(_ id: String) {
        deviceName = aliases[id] ?? ""
        editingDevice = id
    }
    @State private var endpointInput = ""
    @State private var showAdvanced = false
    @State private var removingTarget: (kind: String, id: String, title: String)?
    @State private var showAddresses = false

    private var sync: SyncManager { app.sync }
    private var receiver: PocketListener { app.receiver }
    // Settings remain editable anytime even while background sync is running.
    private var canEditSettings: Bool { !app.busy && sync.pendingID == nil }
    private var actionLocked: Bool {
        app.busy || app.savingModel || sync.running || sync.pendingID != nil || sync.preview != nil || !receiver.preview.isEmpty
    }

    var body: some View {
        List {
            pairingSection
            if !sync.message.isEmpty {
                Label(sync.message, systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !app.pendingPackages.isEmpty {
                Section("待确认的同步资源包") {
                    Text("收到的资源包需要核对来源后才能安装")
                    Button("前往资源包审核") { app.open(.resources) }
                }
            }
            if !receiver.preview.isEmpty {
                Section("收到确认请求") {
                    Text(receiver.preview)
                    Button("保存") { receiver.decide(true) }
                    Button("忽略", role: .cancel) { receiver.decide(false) }
                }
            }
            if sync.pendingID != nil { pendingSection }
            if app.hasSyncGroup { memberSection }
            scopesSection
            if sync.paired && !sync.needsReview { advancedSection }
        }
        .grouped()
        .onAppear {
            sync.reloadFromStore()
            endpointInput = sync.address
            if scenePhase == .active { listenIfNeeded() }
        }
        .onDisappear {
            if !sync.automatic && !showScanner && !showCode { receiver.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { listenIfNeeded() } else { showCode = false }
        }
        .onChange(of: sync.selection) { _, _ in
            endpointInput = sync.address
        }
        .sheet(isPresented: $showCode, onDismiss: { receiver.cancelInvitation(); listenIfNeeded() }) {
            codeSheet
        }
        .onChange(of: receiver.joined) { _, member in
            if !member.isEmpty { showCode = false }
        }
        #if os(iOS)
            .fullScreenCover(isPresented: $showScanner) {
                BoundCodeScannerSheet { invite in
                    Task { await sync.pair(invite: invite, app: app) }
                }
            }
        #else
            .sheet(isPresented: $showScanner) { inviteSheet }
        #endif
        .sheet(isPresented: $pasting) { inviteSheet }
        .alert("设备名称", isPresented: Binding(get: { !editingDevice.isEmpty }, set: { if !$0 { editingDevice = "" } })) {
            TextField("设备名称", text: $deviceName)
            Button("保存") {
                let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                aliases[editingDevice] = name.isEmpty ? nil : name
                UserDefaults.standard.set(aliases, forKey: "sync.deviceNames")
            }.disabled(deviceName.count > 48)
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "移出设备组？",
            isPresented: Binding(
                get: { removingTarget != nil },
                set: { if !$0 { removingTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: removingTarget
        ) { item in
            Button("移出「\(item.title)」", role: .destructive) {
                let target = item
                removingTarget = nil
                Task {
                    if target.kind == "in" {
                        await app.forgetDevice(incomingID: target.id)
                    } else {
                        await app.forgetDevice(outboundID: target.id)
                    }
                }
            }
        } message: { item in
            Text("将「\(item.title)」移出设备组后将停止同步，已同步的角色与聊天记录都会保留")
        }
    }

    private func listenIfNeeded() {
        if !receiver.active && app.hasSyncGroup && !sync.needsReview { receiver.start(app: app) }
    }

    private var pairingSection: some View {
        Section {
            HStack(spacing: 12) {
                Button { showScanner = true } label: {
                    Label("扫码加入", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.themeProminent)
                Button {
                    receiver.start(app: app, invite: true)
                    showCode = true
                } label: {
                    Label("展示配对码", systemImage: "qrcode").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(!canEditSettings || sync.needsReview)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            #if os(iOS)
            Button("粘贴完整邀请") { pasting = true }.disabled(actionLocked || sync.needsReview)
            #endif
            DisclosureGroup("连接方式与中继") {
                Picker("连接方式", selection: $mode) {
                    Text("自动选择").tag("auto")
                    Text("仅直连（含跨网）").tag("direct")
                    Text("仅局域网").tag("lan")
                }
                Toggle("允许使用移动数据", isOn: $cellular)
                if mode == "auto" { TextField("自建中继域名（可选）", text: $relayHost).autocorrectionDisabled() }
                Button("保存") { receiver.configureRelay(relayHost.lowercased(), mode: mode, cellular: cellular, app: app) }
                    .disabled(actionLocked || relayHost.count > 54 || (!relayHost.isEmpty && !PocketNet.isDomain(relayHost)))
            }
        } footer: {
            Text("通过局域网、私人网络或公网地址加入设备组")
        }
    }

    private var codeSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if !receiver.invitation.isEmpty {
                        BoundCodeDisplayView(invite: receiver.invitation)
                        HStack(spacing: 4) {
                            Text("同一局域网会自动发现设备，配对码 15 分钟内有效")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            InfoTip(
                                title: "自动发现",
                                detail: "同一 Wi-Fi 下通过局域网 mDNS 自动发现附近设备；跨网络可使用 Tailscale 或手动填写地址"
                            )
                        }
                        if receiver.endpoints.count > 1 {
                            DisclosureGroup("连不上？手动选择网络地址", isExpanded: $showAddresses) {
                                ForEach(receiver.endpoints, id: \.self) { host in
                                    let selected = receiver.selectedEndpoints
                                    let included = selected.contains(host)
                                    Toggle(host, isOn: Binding(get: { included }, set: { value in
                                        receiver.choose(value ? selected + [host] : selected.filter { $0 != host })
                                    })).disabled(included ? selected.count == 1 : selected.count >= 4)
                                }
                                Button("恢复自动发现") { receiver.choose([]) }
                            }
                        }
                    } else if !receiver.status.isEmpty {
                        Label(receiver.status, systemImage: "info.circle")
                    } else {
                        ProgressView("正在生成配对码…")
                    }
                }
                .padding(24)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("展示配对码")
            .compactTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { showCode = false } }
            }
        }
        .presentationDetents([.large])
    }

    private var memberSection: some View {
        Section {
            ForEach(sync.devices, id: \.self) { id in
                let online = app.isOutboundDeviceOnline(id)
                let realtime = app.isOutboundDeviceRealtime(id)
                let rawLabel = sync.coordinator.store.label(id)
                let route = sync.coordinator.store.forMember(id).lastNetwork
                let title = aliases[id] ?? deviceDisplayName(rawLabel: rawLabel, platform: sync.memberPlatform(id))
                HStack(spacing: 12) {
                    Circle()
                        .fill(online ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body.weight(.medium))
                        Text(id == sync.exchangingID ? "正在同步…" : sync.conflicts(for: id).contains(.model)
                            ? "模型服务待确认" : (realtime || online ? (route.isEmpty ? "已连接" : route) : (sync.memberDetail(id).isEmpty ? "等待上线" : sync.memberDetail(id))))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("改名") { rename(id) }.buttonStyle(.borderless)
                    Button(role: .destructive) {
                        removingTarget = (kind: "out", id: id, title: title)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .tooltipIcon("移出 \(title)", systemImage: "trash")
                    .buttonStyle(.borderless)
                    .disabled(!canEditSettings)
                }
                if !sync.needsReview, sync.scopes.contains("model"), sync.pendingID == nil {
                    if id == sync.selection && (sync.preview != nil || sync.conflicts.contains(.model)) {
                        modelConflictActions
                    } else if sync.conflicts(for: id).contains(.model) {
                        Button("处理配置冲突") { sync.selectDevice(id, app: app) }.disabled(actionLocked)
                    }
                }
            }
            ForEach(app.uniqueIncomingDevices, id: \.self) { id in
                let realtime = receiver.connectedDevices.contains(id)
                let title = aliases[id] ?? deviceDisplayName(rawLabel: id, platform: PocketGroup.shared.platform(id))
                HStack(spacing: 12) {
                    Circle()
                        .fill(realtime ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body.weight(.medium))
                        Text(realtime ? "对方发起连接" : "等待连接")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("改名") { rename(id) }.buttonStyle(.borderless)
                    Button(role: .destructive) {
                        removingTarget = (kind: "in", id: id, title: title)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .tooltipIcon("移出 \(title)", systemImage: "trash")
                    .buttonStyle(.borderless)
                    .disabled(!canEditSettings)
                }
            }
            if !receiver.status.isEmpty {
                Text(receiver.status).font(.footnote).foregroundStyle(.secondary)
            }
            if !sync.needsReview {
                Button {
                    receiver.changed()
                    if sync.paired { Task { await sync.syncNow(manual: true, app: app) } }
                } label: {
                    HStack {
                        Label(sync.running ? "正在同步…" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if sync.running {
                            ProgressView()
                        } else if !sync.lastSync.isEmpty {
                            Text(sync.lastSync).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(actionLocked || sync.scopes.isEmpty)
            }
        } header: {
            HStack(spacing: 4) {
                Text("我的设备（\(app.syncOnlineCount)/\(app.syncTotalCount) 台在线）")
                InfoTip(
                    title: "我的设备",
                    detail: "前台通过实时连接即时同步，后台或待机时按计划自动同步，无法合并时请手动选择"
                )
            }
        } footer: {
            Text("前台即时同步，无法合并时请手动选择")
        }
    }

    @ViewBuilder private var modelConflictActions: some View {
        if let preview = sync.preview {
            Text(preview.summary)
            Button("确认使用对方配置") { Task { await sync.applyPreview(app: app) } }.disabled(sync.running || app.busy)
            Button("取消", role: .cancel) { sync.preview = nil }.disabled(sync.running)
        } else {
            Button("查看对方配置") { Task { await sync.pullPreview(kind: .model, app: app) } }.disabled(actionLocked)
            Button("发送本机配置供对方确认") { Task { await sync.pushManual(kind: .model, app: app) } }
                .disabled(actionLocked || app.service.base.isEmpty)
        }
    }

    private var pendingSection: some View {
        Section("等待对方确认") {
            Text("请在对方设备的「设备同步」页面核对请求并确认")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("查看结果") {
                    Task { await sync.pollPending(app: app) }
                }
                .buttonStyle(.themeProminent)
                .disabled(sync.running)
                Button("撤回", role: .destructive) {
                    Task { await sync.cancelPending() }
                }
                .buttonStyle(.bordered)
                .disabled(sync.running)
            }
        }
    }

    private func save(_ scopes: Set<String>, automatic: Bool, confirm: Bool = false) {
        sync.saveOptions(scopes: scopes, automatic: automatic, confirm: confirm, app: app)
        listenIfNeeded()
    }

    private func scopeGroup(_ name: String, icon: String, kinds: [SyncScopeKind]) -> some View {
        let count = kinds.filter { sync.scopes.contains($0.rawValue) }.count
        return DisclosureGroup {
            ForEach(kinds) { kind in
                Toggle(isOn: Binding(get: { sync.scopes.contains(kind.rawValue) }, set: { on in
                    var next = sync.scopes
                    if on { next.insert(kind.rawValue) } else { next.remove(kind.rawValue) }
                    save(next, automatic: sync.automatic)
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(kind.label)
                        Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } label: {
            HStack {
                Label(name, systemImage: icon)
                Spacer()
                Text("\(count)/\(kinds.count)").monospacedDigit().foregroundStyle(.secondary).font(.subheadline)
            }
        }
    }

    private var scopesSection: some View {
        Section {
            if sync.needsReview {
                Text("请核对同步内容，确认后即可开始自动同步")
                Button("确认同步设置") { save(sync.scopes, automatic: sync.automatic, confirm: true) }
            }
            Toggle("自动同步", isOn: Binding(get: { sync.automatic }, set: { save(sync.scopes, automatic: $0) }))
            Toggle("全部同步", isOn: Binding(get: { sync.scopes == SyncScopeKind.defaults }, set: {
                save($0 ? SyncScopeKind.defaults : [], automatic: sync.automatic)
            }))
            scopeGroup("角色与合集", icon: "shippingbox", kinds: [.characters, .collections])
            scopeGroup("相处与照顾", icon: "heart", kinds: [.preferences, .wardrobe, .care, .events])
            scopeGroup("聊天与记忆", icon: "bubble.left.and.bubble.right", kinds: [.messages, .groups, .summaries, .memories, .worldbook, .model])
        } header: {
            HStack(spacing: 4) {
                Text("同步内容（\(sync.scopes.count)/\(SyncScopeKind.allCases.count)）")
                InfoTip(
                    title: "同步内容",
                    detail: "随时可调整并立即生效。仅同步两端都开启的项目，无法合并时请手动选择"
                )
            }
        } footer: {
            Text("仅同步双方开启的内容")
        }
        .disabled(!canEditSettings)
    }

    @ViewBuilder private var advancedSection: some View {
        Section {
            DisclosureGroup(showAdvanced ? "收起网络与高级设置" : "网络与高级设置", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前通道：\(sync.lastNetwork.isEmpty ? "自动发现" : sync.lastNetwork)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.2:39761", text: $endpointInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                    Button("验证并更新地址") {
                        Task { await sync.verifyEndpoint(endpointInput, app: app) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(endpointInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.running)
                }
                .padding(.vertical, 4)

            }
        }
    }

        @State private var inviteInput = ""
        private var inviteSheet: some View {
            VStack {
                SecureField("粘贴完整入组邀请", text: $inviteInput)
                Button("使用邀请加入设备组") {
                    let raw = inviteInput
                    inviteInput = ""
                    pasting = false
                    showScanner = false
                    Task { await sync.pair(invite: raw, app: app) }
                }
                .buttonStyle(.themeProminent)
                .disabled(inviteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.running)
                Button("取消") { pasting = false; showScanner = false }
            }.padding()
        }

}

#if os(iOS)
    nonisolated private enum QRCodeRenderer {
        // Software CIContext avoids Metal pipeline creation stalls on the main thread when toggling QR mode.
        private static let context = CIContext(options: [.useSoftwareRenderer: true])

        static func render(_ text: String) -> UIImage? {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            filter.correctionLevel = "Q"
            guard let output = filter.outputImage,
                  let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
            return UIImage(cgImage: cgImage)
        }
    }
#endif

private struct BoundCodeDisplayView: View {
    let invite: String
    @State private var compatQr = false
    @State private var marks: [BoundCode.ArcMark]?
    @State private var renderedInvite = ""
    #if os(iOS)
        @State private var cachedQR: UIImage?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var activeMarks: [BoundCode.ArcMark]? {
        renderedInvite == invite ? marks : nil
    }

    var body: some View {
        let currentMarks = activeMarks
        let showQr = compatQr || (renderedInvite == invite && currentMarks == nil)

        VStack(spacing: 14) {
            if showQr {
                #if os(iOS)
                    if let image = cachedQR {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(20)
                            .background(.white, in: RoundedRectangle(cornerRadius: 24))
                            .frame(maxWidth: 276)
                            .accessibilityLabel("加入设备组的通用二维码")
                    } else {
                        ProgressView()
                            .frame(width: 276, height: 276)
                    }
                #else
                    Text(invite).textSelection(.enabled)
                #endif
            } else if let currentMarks {
                ZStack {
                    Circle().fill(Color.white).shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    Canvas { ctx, size in
                        let scale = min(size.width, size.height) / 392.0
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)

                        // Faint guide rings
                        for r in BoundCode.ringRadii {
                            let rad = r * scale
                            let rect = CGRect(x: center.x - rad, y: center.y - rad, width: rad * 2, height: rad * 2)
                            ctx.stroke(Path(ellipseIn: rect), with: .color(Color(red: 0.40, green: 0.32, blue: 0.81).opacity(0.08)), lineWidth: 1 * scale)
                        }

                        // Data marks
                        let ink = Color(red: 0.09, green: 0.09, blue: 0.20)
                        for mark in currentMarks {
                            let rad = mark.radius * scale
                            if mark.startRad == mark.endRad {
                                let px = center.x + rad * cos(mark.startRad)
                                let py = center.y + rad * sin(mark.startRad)
                                let dotR = 2.8 * scale
                                ctx.fill(Path(ellipseIn: CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)), with: .color(ink))
                            } else {
                                var p = Path()
                                p.addArc(center: center, radius: rad, startAngle: .radians(mark.startRad), endAngle: .radians(mark.endRad), clockwise: false)
                                ctx.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: 5.6 * scale, lineCap: .round))
                            }
                        }

                        // Calibration arc + 12-o'clock north calibration dot
                        let calR = 158.0 * scale
                        var cal = Path()
                        cal.addArc(center: center, radius: calR, startAngle: .degrees(-82), endAngle: .degrees(262), clockwise: false)
                        ctx.stroke(cal, with: .color(ink), style: StrokeStyle(lineWidth: 6.4 * scale, lineCap: .round))
                        let dotR = 4.6 * scale
                        ctx.fill(Path(ellipseIn: CGRect(x: center.x - dotR, y: center.y - calR - dotR, width: dotR * 2, height: dotR * 2)), with: .color(ink))

                        // Center circle ring
                        let innerR = 36.0 * scale
                        let innerRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
                        ctx.fill(Path(ellipseIn: innerRect), with: .color(.white))
                        ctx.stroke(Path(ellipseIn: innerRect), with: .color(ink), lineWidth: 5.2 * scale)
                    }
                    TimelineView(.animation(paused: reducedMotion || showQr)) { timeline in
                        let angle = reducedMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 14.0) * (360.0 / 14.0)
                        Circle()
                            .stroke(
                                Color(red: 0.40, green: 0.32, blue: 0.81),
                                style: StrokeStyle(lineWidth: 3.2, lineCap: .round, dash: [76, 18, 22, 18, 44, 18])
                            )
                            .padding(8)
                            .rotationEffect(.degrees(angle))
                    }

                    Image("desket_icon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .frame(width: 280, height: 280)
                .accessibilityLabel("Desket Bound Code 配对码")
            } else {
                ProgressView()
                    .frame(width: 280, height: 280)
            }

            Text(showQr ? "通用二维码，请用另一台设备扫码" : "圆环配对码，请用另一台设备扫码")
                .font(.headline)

            if currentMarks != nil {
                HStack(spacing: 4) {
                    Button(compatQr ? "切换为圆环配对码" : "切换为通用二维码") {
                        compatQr.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    InfoTip(
                        title: "配对码样式",
                        detail: "默认展示 Desket 专用圆环配对码（Desket Bound Code），识别更稳；老旧设备可切换为通用二维码"
                    )
                }
            }
        }
        .task(id: invite) {
            let current = invite
            #if os(iOS)
                let computed = await Task.detached(priority: .userInitiated) { () -> ([BoundCode.ArcMark]?, UIImage?) in
                    (BoundCode.encodeMarks(for: current), QRCodeRenderer.render(current))
                }.value
                guard !Task.isCancelled else { return }
                marks = computed.0
                cachedQR = computed.1
            #else
                let encoded = await Task.detached(priority: .userInitiated) {
                    BoundCode.encodeMarks(for: current)
                }.value
                guard !Task.isCancelled else { return }
                marks = encoded
            #endif
            renderedInvite = current
        }
    }
}
