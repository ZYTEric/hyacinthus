import AVFoundation
import SwiftUI

/// 内嵌相机预览的扫码组件，用于动态二维码签到。
struct QRScannerView: View {
    let title: String
    let status: String
    let onCode: (String) -> Void
    let onClose: () -> Void
    var onPatrol: (() -> Void)? = nil

    @StateObject private var model = ScannerModel()

    var body: some View {
        ZStack {
            CameraPreview(session: model.session, cameraReady: model.cameraReady, model: model)
                .ignoresSafeArea()
            VStack {
                HStack {
                    Text(title)
                        .font(.system(size: 20, weight: .bold))
                    Spacer()
                    Button("关闭") { onClose() }
                        .font(.system(size: 15, weight: .medium))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial)

                Spacer()

                Text(model.hint.isEmpty ? status : model.hint)
                    .font(.system(size: 14))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())

                if let onPatrol {
                    Button("使用巡课签到") { onPatrol() }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                        .padding(.top, 10)
                }
            }
            .padding(.bottom, 40)
        }
        .onAppear { model.start(onCode: onCode) }
        .onDisappear { model.stop() }
    }
}

final class ScannerModel: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    @Published var hint = ""
    /// 相机真正开始出图后置位，UI 借此重建预览层的旋转协调器。
    @Published var cameraReady = false
    let session = AVCaptureSession()

    private var configured = false
    private var onCode: ((String) -> Void)?
    private var lastValue = ""
    private var device: AVCaptureDevice?

    func start(onCode: @escaping (String) -> Void) {
        self.onCode = onCode
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.configure()
                    } else {
                        self.hint = "需要相机权限才能扫码"
                    }
                }
            }
        default:
            hint = "需要相机权限才能扫码"
        }
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
    }

    private func configure() {
        if configured {
            if !session.isRunning { session.startRunning() }
            cameraReady = true
            return
        }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            hint = "相机不可用"
            return
        }
        self.device = device
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()
        configured = true
        session.startRunning()
        cameraReady = true
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue, value != lastValue else { return }
        lastValue = value
        hint = "已识别二维码"
        onCode?(value)
    }

    /// 点按对焦/曝光：devicePoint 为 [0,1] 设备坐标。
    func focus(devicePoint: CGPoint) {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                } else if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
            hint = "已对焦"
        } catch {
            // 对焦失败不影响扫码
        }
    }

    /// 双指缩放：在当前倍率上乘以手势比例并限制在设备范围内。
    func zoom(by factor: CGFloat) {
        guard let device, factor > 0 else { return }
        let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 8)
        let target = max(1, min(maxZoom, device.videoZoomFactor * factor))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = target
            device.unlockForConfiguration()
        } catch {
            // 部分设备不支持变焦
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let cameraReady: Bool
    let model: ScannerModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.attach(session)
        context.coordinator.view = view
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.attach(session)
        uiView.updateRotation()
    }

    final class Coordinator: NSObject {
        private let model: ScannerModel
        weak var view: PreviewView?

        init(model: ScannerModel) {
            self.model = model
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let location = gesture.location(in: view)
            model.focus(devicePoint: view.devicePoint(from: location))
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed else { return }
            model.zoom(by: gesture.scale)
            gesture.scale = 1
        }
    }

    /// 预览方向交给系统 RotationCoordinator 计算并持续跟随屏幕旋转：
    /// 之前固定用传感器方向 + UIScreen 尺寸，iPad 一离开竖屏画面就歪。
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        func attach(_ session: AVCaptureSession) {
            if previewLayer.session !== session {
                previewLayer.session = session
            }
            previewLayer.videoGravity = .resizeAspectFill
            ensureCoordinator()
            updateRotation()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            ensureCoordinator()
            updateRotation()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            ensureCoordinator()
            updateRotation()
        }

        /// 相机输入加入后才有设备可用；相机启动会触发一次 SwiftUI 刷新，届时补建。
        private func ensureCoordinator() {
            guard coordinator == nil,
                  let device = previewLayer.session?.inputs
                      .compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first
            else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device,
                                                                  previewLayer: previewLayer)
            self.coordinator = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                              options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateRotation() }
            }
        }

        func updateRotation() {
            guard let connection = previewLayer.connection else { return }
            guard let coordinator else { return }
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }

        /// 把预览视图坐标换算成 AVCaptureDevice 使用的 [0,1] 点坐标。
        func devicePoint(from location: CGPoint) -> CGPoint {
            previewLayer.captureDevicePointConverted(fromLayerPoint: location)
        }
    }
}
