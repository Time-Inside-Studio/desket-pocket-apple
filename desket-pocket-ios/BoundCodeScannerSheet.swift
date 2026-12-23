import SwiftUI

#if os(iOS)
    import AVFoundation
    import UIKit
    import Vision

    struct BoundCodeScannerSheet: View {
        let onScanned: (String) -> Void
        @Environment(\.dismiss) private var dismiss
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.scenePhase) private var scenePhase

        @State private var authorized: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
        @State private var cameraUnavailable = false
        @State private var torchOn = false
        @State private var hasTorch = false
        @State private var maxZoom: CGFloat = 1.0
        @State private var zoomLevel: CGFloat = 1.0
        @State private var pinchStartZoom: CGFloat = 1.0
        @State private var matched = false
        @State private var focusIndicator: FocusIndicator?
        @State private var hintMessage: String?
        @State private var hintDismissTask: Task<Void, Never>?
        @State private var focusDismissTask: Task<Void, Never>?
        @State private var orbitPhase: Double = 0
        @State private var haloPulse = false
        @State private var manualInvite = ""
        @State private var showManual = false
        @State private var scannerController = ScannerController()

        private struct FocusIndicator: Equatable {
            let id = UUID()
            let point: CGPoint
        }

        private let matchedColor = Color(red: 0.06, green: 0.73, blue: 0.51)
        private let brandIndigo = Color(red: 0.40, green: 0.32, blue: 0.81)

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()

                switch authorized {
                case .authorized:
                    if cameraUnavailable {
                        cameraUnavailableView
                    } else {
                        cameraScannerStage
                    }
                case .notDetermined:
                    requestingPermissionView
                default:
                    permissionDeniedView
                }
            }
            .preferredColorScheme(.dark)
            .statusBarHidden(false)
            .task {
                if authorized == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authorized = granted ? .authorized : .denied
                }
            }
            .onDisappear {
                hintDismissTask?.cancel()
                focusDismissTask?.cancel()
            }
            .sheet(isPresented: $showManual) {
                manualInviteSheet
            }
        }

        // MARK: - Live Scanner Stage

        private var cameraScannerStage: some View {
            GeometryReader { geo in
                let topInset = max(geo.safeAreaInsets.top, 16)
                let bottomInset = max(geo.safeAreaInsets.bottom, 20)
                let topChromeHeight: CGFloat = 68
                let bottomChromeHeight: CGFloat = 136
                let usableHeight = max(200, geo.size.height - topInset - bottomInset - topChromeHeight - bottomChromeHeight)
                let diameter = min(min(geo.size.width * 0.74, usableHeight * 0.86), 312)
                let apertureCenterY = topInset + topChromeHeight + usableHeight * 0.50

                ZStack {
                    CameraScannerRepresentable(
                        controller: scannerController,
                        torchOn: torchOn && !matched && !showManual && scenePhase == .active,
                        zoomLevel: zoomLevel,
                        active: !matched && !showManual && scenePhase == .active,
                        onReady: { torchAvailable, zoomCap in
                            hasTorch = torchAvailable
                            maxZoom = zoomCap
                        },
                        onUnavailable: {
                            cameraUnavailable = true
                        },
                        onCode: { code in
                            handleMatched(code)
                        },
                        onUnrecognizedQR: {
                            showTemporaryHint("未识别到 Desket 配对码，请扫描另一台设备上的二维码")
                        }
                    )
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                guard !matched else { return }
                                handleTapToFocus(at: value.location)
                            }
                    )
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { value in
                                guard !matched, maxZoom > 1.05 else { return }
                                let target = min(max(pinchStartZoom * value.magnification, 1.0), maxZoom)
                                zoomLevel = target
                            }
                            .onEnded { _ in
                                pinchStartZoom = zoomLevel
                            }
                    )

                    viewfinderMaskAndReticle(
                        size: geo.size,
                        diameter: diameter,
                        centerY: apertureCenterY
                    )
                    .allowsHitTesting(false)

                    if let indicator = focusIndicator {
                        focusReticleView
                            .position(indicator.point)
                            .allowsHitTesting(false)
                            .transition(.scale(scale: 1.35).combined(with: .opacity))
                    }

                    VStack(spacing: 0) {
                        topBar
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                        Spacer()
                        bottomDock
                            .padding(.horizontal, 20)
                            .padding(.bottom, 16)
                    }
                }
            }
        }

        private func viewfinderMaskAndReticle(size: CGSize, diameter: CGFloat, centerY: CGFloat) -> some View {
            let center = CGPoint(x: size.width * 0.5, y: centerY)
            let ringColor: Color = matched ? matchedColor : .white

            return ZStack {
                // Dimmed surround with crisp circular aperture
                Color.black.opacity(matched ? 0.62 : 0.52)
                    .ignoresSafeArea()
                    .mask {
                        ZStack {
                            Rectangle()
                            Circle()
                                .frame(width: diameter, height: diameter)
                                .position(center)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
                    .animation(.easeOut(duration: 0.22), value: matched)

                // Soft breathing outer halo
                Circle()
                    .stroke(
                        (matched ? matchedColor : brandIndigo).opacity(matched ? 0.55 : (haloPulse ? 0.42 : 0.16)),
                        lineWidth: matched ? 4 : 2
                    )
                    .frame(width: diameter + 18, height: diameter + 18)
                    .position(center)
                    .animation(.easeInOut(duration: 0.25), value: matched)

                // Segmented orbital ring echoing Desket Bound Code's kinetic ring
                if !matched {
                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.16), style: StrokeStyle(lineWidth: 1.5, dash: [6, 8]))
                        Circle()
                            .trim(from: 0.0, to: 0.22)
                            .stroke(
                                AngularGradient(
                                    colors: [brandIndigo.opacity(0.0), brandIndigo, .cyan, .white],
                                    center: .center
                                ),
                                style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
                            )
                            .rotationEffect(.degrees(reducedMotion ? -90 : orbitPhase))
                    }
                    .frame(width: diameter + 12, height: diameter + 12)
                    .position(center)
                }

                // Crisp aperture border
                Circle()
                    .strokeBorder(ringColor.opacity(matched ? 1.0 : 0.92), lineWidth: matched ? 3.5 : 2.4)
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(matched ? 1.02 : 1.0)
                    .position(center)
                    .animation(.spring(duration: 0.3, bounce: 0.35), value: matched)

                // Subtle 12-o'clock calibration dot nod (Desket Bound Code north notch)
                if !matched {
                    Circle()
                        .fill(.white.opacity(0.75))
                        .frame(width: 5, height: 5)
                        .position(x: center.x, y: center.y - diameter * 0.5 - 6)
                }

                // Match confirmation badge
                if matched {
                    ZStack {
                        Circle()
                            .fill(matchedColor.opacity(0.22))
                            .frame(width: 84, height: 84)
                        Circle()
                            .fill(matchedColor)
                            .frame(width: 60, height: 60)
                            .shadow(color: matchedColor.opacity(0.45), radius: 14)
                        Image(systemName: "checkmark")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .position(center)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .onAppear {
                guard !reducedMotion else { return }
                withAnimation(.linear(duration: 3.2).repeatForever(autoreverses: false)) {
                    orbitPhase = 360
                }
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                    haloPulse = true
                }
            }
        }

        private var focusReticleView: some View {
            Circle()
                .strokeBorder(Color.yellow.opacity(0.92), lineWidth: 1.8)
                .background(Circle().fill(Color.yellow.opacity(0.10)))
                .frame(width: 64, height: 64)
        }

        // MARK: - Top Floating Header

        private var topBar: some View {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                }
                .tooltipIcon("关闭扫码", systemImage: "xmark", minTouchTarget: false)

                Spacer()

                VStack(spacing: 2) {
                    Text("扫码加入设备组")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("圆环配对码（兼容二维码）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))

                Spacer()

                if hasTorch {
                    Button {
                        torchOn.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(torchOn ? Color.black : Color.white)
                            .frame(width: 44, height: 44)
                            .background(
                                torchOn ? AnyShapeStyle(Color.yellow.opacity(0.92)) : AnyShapeStyle(.ultraThinMaterial),
                                in: Circle()
                            )
                            .overlay(Circle().strokeBorder(.white.opacity(torchOn ? 0.4 : 0.18), lineWidth: 0.75))
                    }
                    .disabled(matched)
                    .tooltipIcon(torchOn ? "关闭补光" : "打开补光", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill", minTouchTarget: false)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
        }

        // MARK: - Bottom Action Dock

        private var bottomDock: some View {
            VStack(spacing: 14) {
                // Dynamic status pill
                HStack(spacing: 8) {
                    if matched {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(matchedColor)
                        Text("已识别配对码，正在加入设备组…")
                            .foregroundStyle(.white)
                    } else if let hintMessage {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                        Text(hintMessage)
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "viewfinder.circle")
                            .foregroundStyle(.white.opacity(0.85))
                        Text("将圆环配对码或二维码对准圆框")
                            .foregroundStyle(.white)
                    }
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        matched ? matchedColor.opacity(0.55) : (hintMessage != nil ? Color.orange.opacity(0.5) : .white.opacity(0.16)),
                        lineWidth: 1
                    )
                )
                .animation(.snappy(duration: 0.22), value: matched)
                .animation(.snappy(duration: 0.22), value: hintMessage)

                // Quick controls: Zoom + Manual Paste
                HStack(spacing: 12) {
                    if maxZoom >= 1.8 {
                        zoomControlPill
                    }

                    Button {
                        showManual = true
                    } label: {
                        Label("粘贴邀请配对", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                    }
                    .disabled(matched)
                }
            }
        }

        private var zoomControlPill: some View {
            let isZoomed = zoomLevel >= 1.5
            let targetZoom: CGFloat = min(2.0, maxZoom)
            return HStack(spacing: 2) {
                zoomChip(label: "1×", selected: !isZoomed) {
                    withAnimation(.snappy(duration: 0.2)) {
                        zoomLevel = 1.0
                        pinchStartZoom = 1.0
                    }
                }
                zoomChip(label: String(format: "%.0f×", targetZoom), selected: isZoomed) {
                    withAnimation(.snappy(duration: 0.2)) {
                        zoomLevel = targetZoom
                        pinchStartZoom = targetZoom
                    }
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
            .disabled(matched)
        }

        private func zoomChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(label)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(selected ? .black : .white.opacity(0.85))
                    .frame(minWidth: 34, minHeight: 30)
                    .background(selected ? Color.white : Color.clear, in: Capsule())
            }
            .buttonStyle(.plain)
        }

        // MARK: - Fallback & Permission States

        private var requestingPermissionView: some View {
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("正在请求相机权限…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }

        private var permissionDeniedView: some View {
            fallbackContainer(
                symbol: "camera.fill",
                title: "需要相机权限",
                description: "请在系统设置中允许 Desket Pocket 访问相机，以扫描对方设备的圆环配对码或兼容二维码"
            ) {
                Button("前往系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button("改用文本邀请配对") { showManual = true }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .controlSize(.large)
            }
        }

        private var cameraUnavailableView: some View {
            fallbackContainer(
                symbol: "video.slash.fill",
                title: "当前设备无法使用后置相机",
                description: "可以直接从对方设备「设备同步」复制邀请链接进行配对"
            ) {
                Button("粘贴配对邀请") { showManual = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }

        private func fallbackContainer<Actions: View>(
            symbol: String,
            title: String,
            description: String,
            @ViewBuilder actions: () -> Actions
        ) -> some View {
            ZStack {
                RadialGradient(
                    colors: [brandIndigo.opacity(0.28), .black],
                    center: .top, startRadius: 20, endRadius: 420
                )
                .ignoresSafeArea()

                VStack {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .tooltipIcon("关闭扫码", systemImage: "xmark", minTouchTarget: false)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                    Spacer()

                    VStack(spacing: 18) {
                        Image(systemName: symbol)
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 76, height: 76)
                            .background(brandIndigo.opacity(0.28), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))

                        VStack(spacing: 8) {
                            Text(title)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(description)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 300)
                        }

                        VStack(spacing: 10) {
                            actions()
                        }
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 24)

                    Spacer()
                }
            }
        }

        // MARK: - Manual Invite Sheet

        private var manualInviteSheet: some View {
            let trimmed = manualInvite.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = trimmed.isEmpty ? nil : BoundCode.parseInvite(trimmed)

            return NavigationStack {
                Form {
                    Section {
                        SecureField("粘贴对方设备完整配对邀请", text: $manualInvite)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        PasteButton(payloadType: String.self) { items in
                            if let first = items.first {
                                manualInvite = first.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } header: {
                        Text("配对邀请")
                    } footer: {
                        if let parsed {
                            Label("邀请格式有效，包含 \(parsed.endpoints.count) 个可用连接地址", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else if !trimmed.isEmpty {
                            Label("格式不完整，请在对方设备「设备同步」重新复制完整邀请", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else {
                            Text("在对方设备「设备同步」页面复制完整配对邀请并粘贴到此处")
                        }
                    }
                }
                .navigationTitle("使用邀请配对")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showManual = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("连接") {
                            let val = parsed?.raw ?? trimmed
                            showManual = false
                            onScanned(val)
                            dismiss()
                        }
                        .disabled(parsed == nil)
                    }
                }
            }
            .presentationDetents([.medium])
        }

        // MARK: - Interaction Handlers

        private func handleMatched(_ code: String) {
            guard !matched else { return }
            withAnimation(.spring(duration: 0.3, bounce: 0.35)) {
                matched = true
                torchOn = false
                hintMessage = nil
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                onScanned(code)
                dismiss()
            }
        }

        private func handleTapToFocus(at location: CGPoint) {
            scannerController.focus(at: location)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(duration: 0.22)) {
                focusIndicator = FocusIndicator(point: location)
            }
            focusDismissTask?.cancel()
            focusDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    focusIndicator = nil
                }
            }
        }

        private func showTemporaryHint(_ message: String) {
            guard !matched, hintMessage == nil else { return }
            hintMessage = message
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            hintDismissTask?.cancel()
            hintDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2400))
                guard !Task.isCancelled else { return }
                hintMessage = nil
            }
        }
    }

    // MARK: - Camera Bridge & Optical Pipeline

    @MainActor
    private final class ScannerController {
        fileprivate weak var coordinator: CameraScannerRepresentable.Coordinator?
        fileprivate weak var previewView: CameraScannerRepresentable.PreviewView?
        var onReady: ((Bool, CGFloat) -> Void)?
        var onUnavailable: (() -> Void)?
        var onCode: ((String) -> Void)?
        var onUnrecognizedQR: (() -> Void)?

        func focus(at viewPoint: CGPoint) {
            guard let previewView, let coordinator else { return }
            let devicePoint = previewView.previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
            coordinator.focus(at: devicePoint)
        }
    }

    private struct CameraScannerRepresentable: UIViewRepresentable {
        let controller: ScannerController
        let torchOn: Bool
        let zoomLevel: CGFloat
        let active: Bool
        let onReady: (Bool, CGFloat) -> Void
        let onUnavailable: () -> Void
        let onCode: (String) -> Void
        let onUnrecognizedQR: () -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(controller: controller)
        }

        func makeUIView(context: Context) -> PreviewView {
            let view = PreviewView()
            controller.coordinator = context.coordinator
            controller.previewView = view
            controller.onReady = onReady
            controller.onUnavailable = onUnavailable
            controller.onCode = onCode
            controller.onUnrecognizedQR = onUnrecognizedQR
            context.coordinator.start(in: view)
            return view
        }

        func updateUIView(_ uiView: PreviewView, context: Context) {
            controller.onReady = onReady
            controller.onUnavailable = onUnavailable
            controller.onCode = onCode
            controller.onUnrecognizedQR = onUnrecognizedQR
            context.coordinator.setTorch(torchOn)
            context.coordinator.setZoom(zoomLevel)
            context.coordinator.setActive(active)
        }

        static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
            coordinator.stop()
        }

        final class PreviewView: UIView {
            override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
            var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

            override func layoutSubviews() {
                super.layoutSubviews()
                updateVideoOrientation()
            }

            func updateVideoOrientation() {
                guard let connection = previewLayer.connection else { return }
                let orientation = window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
                let angle: CGFloat
                switch orientation {
                case .landscapeRight: angle = 0
                case .portraitUpsideDown: angle = 270
                case .landscapeLeft: angle = 180
                default: angle = 90
                }
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
        }

        nonisolated final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
            private let session = AVCaptureSession()
            private let queue = DispatchQueue(label: "desket.pocket.scanner", qos: .userInitiated)
            private var device: AVCaptureDevice?
            private var baseZoomFactor: CGFloat = 1.0
            private var configured = false
            private var busy = false
            private var found = false
            private var paused = false
            private var frameCounter = 0
            private var lastDecodeTimestamp: CFTimeInterval = 0
            private var lastHintTimestamp: CFTimeInterval = 0
            private let qrRequest: VNDetectBarcodesRequest = {
                let req = VNDetectBarcodesRequest()
                req.symbologies = [.qr]
                return req
            }()
            private let controller: ScannerController

            init(controller: ScannerController) {
                self.controller = controller
            }

            func start(in view: PreviewView) {
                Task { @MainActor in
                    view.previewLayer.session = session
                    view.previewLayer.videoGravity = .resizeAspectFill
                    view.updateVideoOrientation()
                }
                queue.async { [weak self] in
                    guard let self else { return }
                    self.session.beginConfiguration()
                    if self.session.canSetSessionPreset(.hd1920x1080) {
                        self.session.sessionPreset = .hd1920x1080
                    } else {
                        self.session.sessionPreset = .hd1280x720
                    }

                    // Prefer multi-camera devices on Pro iPhones so macro focus engages automatically at close range
                    let discovery = AVCaptureDevice.DiscoverySession(
                        deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
                        mediaType: .video,
                        position: .back
                    )
                    guard let cam = discovery.devices.first,
                        let input = try? AVCaptureDeviceInput(device: cam),
                        self.session.canAddInput(input)
                    else {
                        self.session.commitConfiguration()
                        let ctrl = self.controller
                        Task { @MainActor in ctrl.onUnavailable?() }
                        return
                    }

                    self.device = cam
                    let baseZoom: CGFloat
                    if let firstSwitch = cam.virtualDeviceSwitchOverVideoZoomFactors.first {
                        baseZoom = min(
                            max(CGFloat(firstSwitch.doubleValue), cam.minAvailableVideoZoomFactor),
                            cam.maxAvailableVideoZoomFactor
                        )
                    } else {
                        baseZoom = 1.0
                    }
                    self.baseZoomFactor = baseZoom

                    do {
                        try cam.lockForConfiguration()
                        if cam.isFocusModeSupported(.continuousAutoFocus) {
                            cam.focusMode = .continuousAutoFocus
                        }
                        if cam.isFocusPointOfInterestSupported {
                            cam.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                        }
                        if cam.isAutoFocusRangeRestrictionSupported {
                            cam.autoFocusRangeRestriction = .near
                        }
                        if cam.isExposureModeSupported(.continuousAutoExposure) {
                            cam.exposureMode = .continuousAutoExposure
                        }
                        if cam.isExposurePointOfInterestSupported {
                            cam.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
                        }
                        cam.videoZoomFactor = baseZoom
                        cam.unlockForConfiguration()
                    } catch {
                        // Continue with camera defaults if configuration lock fails
                    }

                    self.session.addInput(input)

                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    if self.session.canAddOutput(output) { self.session.addOutput(output) }
                    self.session.commitConfiguration()
                    self.configured = true

                    let hasTorch = cam.hasTorch
                    let maxUserZoom = min(3.0, cam.maxAvailableVideoZoomFactor / max(1.0, baseZoom))
                    let ctrl = self.controller
                    Task { @MainActor in
                        view.updateVideoOrientation()
                        ctrl.onReady?(hasTorch, max(1.0, maxUserZoom))
                    }
                    if !self.paused && !self.found {
                        self.session.startRunning()
                    }
                }
            }

            func setTorch(_ on: Bool) {
                queue.async { [weak self] in
                    guard let dev = self?.device, dev.hasTorch else { return }
                    let target: AVCaptureDevice.TorchMode = on ? .on : .off
                    guard dev.torchMode != target else { return }
                    try? dev.lockForConfiguration()
                    dev.torchMode = target
                    dev.unlockForConfiguration()
                }
            }

            func setZoom(_ relativeZoom: CGFloat) {
                queue.async { [weak self] in
                    guard let self, let dev = self.device else { return }
                    let clamped = min(
                        max(self.baseZoomFactor * relativeZoom, dev.minAvailableVideoZoomFactor),
                        min(self.baseZoomFactor * 3.0, dev.maxAvailableVideoZoomFactor)
                    )
                    guard abs(dev.videoZoomFactor - clamped) > 0.01 else { return }
                    try? dev.lockForConfiguration()
                    dev.ramp(toVideoZoomFactor: clamped, withRate: 8.0)
                    dev.unlockForConfiguration()
                }
            }

            func focus(at devicePoint: CGPoint) {
                queue.async { [weak self] in
                    guard let dev = self?.device else { return }
                    let clamped = CGPoint(
                        x: min(max(devicePoint.x, 0.0), 1.0),
                        y: min(max(devicePoint.y, 0.0), 1.0)
                    )
                    try? dev.lockForConfiguration()
                    if dev.isFocusPointOfInterestSupported {
                        dev.focusPointOfInterest = clamped
                        if dev.isFocusModeSupported(.continuousAutoFocus) {
                            dev.focusMode = .continuousAutoFocus
                        } else if dev.isFocusModeSupported(.autoFocus) {
                            dev.focusMode = .autoFocus
                        }
                    }
                    if dev.isExposurePointOfInterestSupported {
                        dev.exposurePointOfInterest = clamped
                        if dev.isExposureModeSupported(.continuousAutoExposure) {
                            dev.exposureMode = .continuousAutoExposure
                        }
                    }
                    dev.unlockForConfiguration()
                }
            }

            func setActive(_ active: Bool) {
                queue.async { [weak self] in
                    guard let self else { return }
                    let shouldPause = !active
                    guard self.paused != shouldPause else { return }
                    self.paused = shouldPause
                    guard self.configured else { return }
                    if shouldPause {
                        if self.session.isRunning { self.session.stopRunning() }
                    } else if !self.found, !self.session.isRunning {
                        self.session.startRunning()
                    }
                }
            }

            func stop() {
                queue.async { [weak self] in
                    guard let self else { return }
                    self.paused = true
                    if let dev = self.device, dev.hasTorch {
                        try? dev.lockForConfiguration()
                        dev.torchMode = .off
                        dev.unlockForConfiguration()
                    }
                    if self.session.isRunning { self.session.stopRunning() }
                }
            }

            func captureOutput(
                _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
            ) {
                guard !found, !paused, !busy else { return }
                let now = CACurrentMediaTime()
                // Throttle heavy optical + Vision decoding to ~6 FPS to keep CPU/ANE cool & battery low
                guard now - lastDecodeTimestamp >= 0.16 else { return }
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                lastDecodeTimestamp = now
                busy = true
                defer { busy = false }
                frameCounter &+= 1

                // 1. Try Desket Bound Code v1/v2 optical conic + projective homography decoder on Y-plane
                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                var decodedBoundCode: BoundCode.Invite?
                if let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
                    let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
                    let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
                    let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    decodedBoundCode = BoundCode.decodeLumaPlane(
                        baseAddress: ptr,
                        width: width,
                        height: height,
                        bytesPerRow: bytesPerRow,
                        includeFullFrameFallback: (frameCounter % 3 == 0)
                    )
                }
                CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

                if let invite = decodedBoundCode {
                    found = true
                    let raw = invite.raw
                    let ctrl = controller
                    Task { @MainActor in ctrl.onCode?(raw) }
                    return
                }

                // 2. Fallback to standard QR code (compat invite QR) via Vision
                let request = qrRequest
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
                if (try? handler.perform([request])) != nil,
                    let results = request.results, !results.isEmpty
                {
                    var sawNonDesketQR = false
                    for item in results {
                        if let payload = item.payloadStringValue {
                            if BoundCode.parseInvite(payload) != nil {
                                found = true
                                let ctrl = controller
                                Task { @MainActor in ctrl.onCode?(payload) }
                                return
                            } else if !payload.isEmpty {
                                sawNonDesketQR = true
                            }
                        }
                    }
                    if sawNonDesketQR {
                        let now = CACurrentMediaTime()
                        if now - lastHintTimestamp > 3.0 {
                            lastHintTimestamp = now
                            let ctrl = controller
                            Task { @MainActor in ctrl.onUnrecognizedQR?() }
                        }
                    }
                }
            }
        }
    }
#endif
