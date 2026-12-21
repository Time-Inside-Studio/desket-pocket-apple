import SwiftUI

#if os(iOS)
    import AVFoundation
    import UIKit
    import Vision

    struct BoundCodeScannerSheet: View {
        let onScanned: (String) -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var authorized: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
        @State private var torchOn = false
        @State private var hasTorch = false
        @State private var scanning = true
        @State private var ringPhase: Double = 0
        @State private var manualInvite = ""
        @State private var showManual = false

        var body: some View {
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    switch authorized {
                    case .authorized:
                        CameraScannerRepresentable(torchOn: torchOn, hasTorch: $hasTorch) { code in
                            guard scanning else { return }
                            scanning = false
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            onScanned(code)
                            dismiss()
                        }
                        .ignoresSafeArea()
                        viewfinderOverlay
                    case .notDetermined:
                        ProgressView("请求相机权限…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    default:
                        ContentUnavailableView {
                            Label("需要相机权限", systemImage: "camera.fill")
                                .foregroundStyle(.white)
                        } description: {
                            Text("请在系统设置中允许 Desket Pocket 访问相机，以扫描电脑端的圆环配对码或二维码。")
                                .foregroundStyle(.white.opacity(0.8))
                        } actions: {
                            Button("前往系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("粘贴配对邀请") { showManual = true }
                                .buttonStyle(.bordered)
                                .tint(.white)
                        }
                    }
                }
                .navigationTitle("扫码连接电脑")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    if hasTorch && authorized == .authorized {
                        ToolbarItem(placement: .primaryAction) {
                            Button(torchOn ? "关闭补光" : "打开补光", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill") {
                                torchOn.toggle()
                            }
                        }
                    }
                }
                .task {
                    if authorized == .notDetermined {
                        let granted = await AVCaptureDevice.requestAccess(for: .video)
                        authorized = granted ? .authorized : .denied
                    }
                }
                .sheet(isPresented: $showManual) {
                    NavigationStack {
                        Form {
                            Section {
                                SecureField("粘贴电脑端配对邀请", text: $manualInvite)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } footer: {
                                Text("在电脑端「设备同步」页面复制完整邀请链接粘贴到此处。")
                            }
                        }
                        .navigationTitle("使用邀请配对")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("取消") { showManual = false } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("连接") {
                                    let val = manualInvite.trimmingCharacters(in: .whitespacesAndNewlines)
                                    showManual = false
                                    onScanned(val)
                                    dismiss()
                                }
                                .disabled(manualInvite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    .presentationDetents([.medium])
                }
            }
        }

        private var viewfinderOverlay: some View {
            GeometryReader { geo in
                let diameter = min(geo.size.width, geo.size.height) * 0.70
                ZStack {
                    Color.black.opacity(0.48)
                        .ignoresSafeArea()
                        .mask {
                            Rectangle()
                                .overlay {
                                    Circle()
                                        .frame(width: diameter, height: diameter)
                                        .blendMode(.destinationOut)
                                }
                                .compositingGroup()
                        }

                    Circle()
                        .strokeBorder(.white.opacity(0.32), lineWidth: 2)
                        .frame(width: diameter, height: diameter)

                    Circle()
                        .trim(from: 0, to: 0.24)
                        .stroke(
                            AngularGradient(colors: [.indigo, .cyan, .white], center: .center),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                        )
                        .frame(width: diameter + 10, height: diameter + 10)
                        .rotationEffect(.degrees(ringPhase))
                        .onAppear {
                            withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
                                ringPhase = 360
                            }
                        }

                    VStack {
                        Spacer()
                        VStack(spacing: 12) {
                            Text("对准电脑上的圆环配对码或二维码")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())

                            Button("改用文本邀请") { showManual = true }
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.bottom, 20)
                        }
                    }
                }
            }
        }
    }

    private struct CameraScannerRepresentable: UIViewRepresentable {
        let torchOn: Bool
        @Binding var hasTorch: Bool
        let onCode: (String) -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(onCode: onCode)
        }

        func makeUIView(context: Context) -> PreviewView {
            let view = PreviewView()
            context.coordinator.start(in: view) { available in
                Task { @MainActor in hasTorch = available }
            }
            return view
        }

        func updateUIView(_ uiView: PreviewView, context: Context) {
            context.coordinator.setTorch(torchOn)
        }

        static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
            coordinator.stop()
        }

        final class PreviewView: UIView {
            override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
            var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        }

        nonisolated final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
            private let session = AVCaptureSession()
            private let queue = DispatchQueue(label: "desket.pocket.scanner", qos: .userInitiated)
            private var device: AVCaptureDevice?
            private var busy = false
            private var found = false
            private let onCode: @MainActor (String) -> Void

            init(onCode: @escaping @MainActor (String) -> Void) {
                self.onCode = onCode
            }

            func start(in view: PreviewView, onTorchCheck: @escaping @Sendable (Bool) -> Void) {
                Task { @MainActor in
                    view.previewLayer.session = session
                    view.previewLayer.videoGravity = .resizeAspectFill
                }
                queue.async { [weak self] in
                    guard let self else { return }
                    self.session.beginConfiguration()
                    self.session.sessionPreset = .hd1280x720
                    guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                        let input = try? AVCaptureDeviceInput(device: cam),
                        self.session.canAddInput(input)
                    else {
                        self.session.commitConfiguration()
                        return
                    }
                    self.device = cam
                    onTorchCheck(cam.hasTorch)
                    self.session.addInput(input)

                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    if self.session.canAddOutput(output) { self.session.addOutput(output) }
                    self.session.commitConfiguration()
                    self.session.startRunning()
                }
            }

            func setTorch(_ on: Bool) {
                queue.async { [weak self] in
                    guard let dev = self?.device, dev.hasTorch else { return }
                    try? dev.lockForConfiguration()
                    dev.torchMode = on ? .on : .off
                    dev.unlockForConfiguration()
                }
            }

            func stop() {
                queue.async { [weak self] in
                    guard let self else { return }
                    if let dev = self.device, dev.hasTorch {
                        try? dev.lockForConfiguration()
                        dev.torchMode = .off
                        dev.unlockForConfiguration()
                    }
                    self.session.stopRunning()
                }
            }

            func captureOutput(
                _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
            ) {
                guard !found, !busy, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                busy = true
                defer { busy = false }

                // 1. Try Desket Bound Code v1/v2 optical ring decoder on Y-plane (8-bit grayscale)
                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
                let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
                let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
                var luma: [UInt8] = []
                if let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
                    luma = [UInt8](repeating: 0, count: width * height)
                    let src = base.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        luma.withUnsafeMutableBufferPointer { dst in
                            dst.baseAddress!.advanced(by: y * width).update(from: src.advanced(by: y * bytesPerRow), count: width)
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

                if !luma.isEmpty, let invite = BoundCode.decodeGrayscale(luma, width: width, height: height) {
                    found = true
                    let raw = invite.raw
                    Task { @MainActor [onCode] in onCode(raw) }
                    return
                }

                // 2. Fallback to standard QR code (compat invite QR) via Vision
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
                if (try? handler.perform([request])) != nil,
                    let results = request.results
                {
                    for item in results {
                        if let payload = item.payloadStringValue, BoundCode.parseInvite(payload) != nil {
                            found = true
                            Task { @MainActor [onCode] in onCode(payload) }
                            return
                        }
                    }
                }
            }
        }
    }
#endif
