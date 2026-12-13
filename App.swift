import SwiftUI
import UIKit
import AVFoundation
import Photos

// MARK: - App

@main
struct PoseGuideApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
                .ignoresSafeArea()
        }
    }
}

struct CameraView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CameraViewController {
        return CameraViewController()
    }
    func updateUIViewController(_ uiViewController: CameraViewController, context: Context) {
    }
}

// MARK: - 构图辅助层（三分线跟随真实成像画幅）

final class CompositionOverlayView: UIView {

    /// 相机实际成像区域在视图坐标系中的矩形（由预览层换算得出）
    var frameRect: CGRect = .zero {
        didSet {
            if oldValue != frameRect { setNeedsDisplay() }
        }
    }

    var showsGrid: Bool = true {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              frameRect.width > 1, frameRect.height > 1 else { return }
        context.clear(bounds)

        // 画幅之外的区域压暗，明确"拍到的范围"
        let dim = UIBezierPath(rect: bounds)
        dim.append(UIBezierPath(rect: frameRect))
        dim.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()

        // 画幅边框
        let border = UIBezierPath(rect: frameRect.insetBy(dx: 0.5, dy: 0.5))
        UIColor.white.withAlphaComponent(0.85).setStroke()
        border.lineWidth = 1
        border.stroke()

        guard showsGrid else { return }

        // 三分线
        let thirds = UIBezierPath()
        for i in 1..<3 {
            let x = frameRect.minX + frameRect.width * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: x, y: frameRect.minY))
            thirds.addLine(to: CGPoint(x: x, y: frameRect.maxY))

            let y = frameRect.minY + frameRect.height * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: frameRect.minX, y: y))
            thirds.addLine(to: CGPoint(x: frameRect.maxX, y: y))
        }
        UIColor.white.withAlphaComponent(0.7).setStroke()
        thirds.lineWidth = 1
        thirds.setLineDash([6, 5], count: 2, phase: 0)
        thirds.stroke()

        // 四个交叉点
        UIColor.white.withAlphaComponent(0.95).setFill()
        for i in 1...2 {
            for j in 1...2 {
                let point = CGPoint(
                    x: frameRect.minX + frameRect.width * CGFloat(i) / 3,
                    y: frameRect.minY + frameRect.height * CGFloat(j) / 3
                )
                UIBezierPath(ovalIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)).fill()
            }
        }
    }
}

// MARK: - 相机控制器

final class CameraViewController: UIViewController {

    // 会话与输出
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.h.poseguide.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isSessionConfigured = false
    private var isCapturing = false

    // 状态
    private var isFront = true

    // 界面
    private let overlayView = CompositionOverlayView()
    private let flashView = UIView()
    private let hintLabel = UILabel()
    private let gridButton = UIButton(type: .system)
    private let flipButton = UIButton(type: .system)
    private let shutterButton = UIButton(type: .custom)
    private var hintWorkItem: DispatchWorkItem?

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupPreview()
        setupUI()
        observeAppLifecycle()
        requestCameraAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
        overlayView.frame = view.bounds
        flashView.frame = view.bounds
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
        updateOverlayFrame()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    // MARK: 预览

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        // 用 resizeAspect 而不是 resizeAspectFill：完整显示成像画幅，
        // 三分线才能和真正拍出来的照片严格对应
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = view.bounds
        view.layer.insertSublayer(previewLayer, at: 0)
    }

    /// 把相机成像区域换算成视图坐标，三分线画在这个区域里
    private func updateOverlayFrame() {
        guard previewLayer != nil,
              previewLayer.bounds.width > 0,
              previewLayer.connection != nil else { return }

        let topLeft = previewLayer.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: 0, y: 0))
        let bottomRight = previewLayer.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: 1, y: 1))
        let rect = CGRect(
            x: min(topLeft.x, bottomRight.x),
            y: min(topLeft.y, bottomRight.y),
            width: abs(bottomRight.x - topLeft.x),
            height: abs(bottomRight.y - topLeft.y)
        ).intersection(previewLayer.bounds)

        guard !rect.isNull, rect.width > 1, rect.height > 1 else { return }
        overlayView.frameRect = rect
    }

    // MARK: 界面

    private func setupUI() {
        overlayView.frame = view.bounds
        overlayView.showsGrid = true

        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false

        hintLabel.text = "把主体放在交叉点上，留出呼吸空间"
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.numberOfLines = 2

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        gridButton.setImage(UIImage(systemName: "square.grid.3x3", withConfiguration: symbolConfig), for: .normal)
        flipButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera", withConfiguration: symbolConfig), for: .normal)
        gridButton.tintColor = .systemGreen
        flipButton.tintColor = .white
        style(round: gridButton)
        style(round: flipButton)
        gridButton.addTarget(self, action: #selector(toggleGrid), for: .touchUpInside)
        flipButton.addTarget(self, action: #selector(flip), for: .touchUpInside)

        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 4
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
        shutterButton.layer.masksToBounds = true
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        [overlayView, flashView, hintLabel, gridButton, shutterButton, flipButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        NSLayoutConstraint.activate([
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            flashView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            flashView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            flashView.topAnchor.constraint(equalTo: view.topAnchor),
            flashView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            hintLabel.widthAnchor.constraint(equalToConstant: 262),
            hintLabel.heightAnchor.constraint(equalToConstant: 36),

            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -32),
            shutterButton.widthAnchor.constraint(equalToConstant: 76),
            shutterButton.heightAnchor.constraint(equalToConstant: 76),

            gridButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            gridButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            gridButton.widthAnchor.constraint(equalToConstant: 48),
            gridButton.heightAnchor.constraint(equalToConstant: 48),

            flipButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            flipButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            flipButton.widthAnchor.constraint(equalToConstant: 48),
            flipButton.heightAnchor.constraint(equalToConstant: 48)
        ])
    }

    private func style(round button: UIButton) {
        button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        button.layer.cornerRadius = 24
        button.layer.masksToBounds = true
    }

    // MARK: 交互

    @objc private func toggleGrid() {
        overlayView.showsGrid.toggle()
        gridButton.tintColor = overlayView.showsGrid ? .systemGreen : .white
        UISelectionFeedbackGenerator().selectionChanged()
        refreshHint()
    }

    @objc private func flip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let targetIsFront = !isFront
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            let switched = self.switchInput(to: targetIsFront ? .front : .back)
            self.session.commitConfiguration()

            guard switched else { return }
            DispatchQueue.main.async {
                self.isFront = targetIsFront
                self.refreshPreviewConnection()
            }
        }
    }

    @objc private func shutterDown() {
        UIView.animate(withDuration: 0.12) {
            self.shutterButton.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
        }
    }

    @objc private func shutterUp() {
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.5) {
            self.shutterButton.transform = .identity
        }
    }

    @objc private func shutterTapped() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        playShutterFlash()
        capturePhoto()
    }

    private func playShutterFlash() {
        flashView.alpha = 0.9
        UIView.animate(withDuration: 0.3, animations: {
            self.flashView.alpha = 0
        })
    }

    // MARK: 提示文案

    private func showHint(_ text: String) {
        hintWorkItem?.cancel()
        hintLabel.text = text
        let item = DispatchWorkItem { [weak self] in
            self?.refreshHint()
        }
        hintWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: item)
    }

    private func refreshHint() {
        hintLabel.text = overlayView.showsGrid
            ? "把主体放在交叉点上，留出呼吸空间"
            : "左下角可开启三分构图辅助"
    }

    // MARK: 相机配置

    private func requestCameraAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureSession()
                } else {
                    DispatchQueue.main.async {
                        self.showHint("请在「设置 → 构图教练」中允许使用相机")
                    }
                }
            }
        default:
            showHint("请在「设置 → 构图教练」中允许使用相机")
        }
    }

    private func configureSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            if !self.isSessionConfigured {
                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    self.photoOutput.maxPhotoQualityPrioritization = .quality
                }
                self.isSessionConfigured = true
            }

            _ = self.switchInput(to: .front)
            self.session.commitConfiguration()

            if !self.session.isRunning {
                self.session.startRunning()
            }

            DispatchQueue.main.async {
                self.isFront = true
                self.refreshPreviewConnection()
            }
        }
    }

    /// 切换视频输入。必须在 beginConfiguration / commitConfiguration 之间调用。
    @discardableResult
    private func switchInput(to position: AVCaptureDevice.Position) -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let newInput = try? AVCaptureDeviceInput(device: device) else {
            return false
        }

        let previous = currentInput
        if let previous = previous {
            session.removeInput(previous)
        }

        if session.canAddInput(newInput) {
            session.addInput(newInput)
            currentInput = newInput
            return true
        }

        // 失败则回滚到原输入
        if let previous = previous, session.canAddInput(previous) {
            session.addInput(previous)
            currentInput = previous
        }
        return false
    }

    /// 预览镜像必须设在 previewLayer 的 connection 上，而不是 input 的 connection 上。
    private func applyMirroring() {
        guard let connection = previewLayer.connection else { return }

        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = isFront
        }

        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
    }

    /// 切换输入后预览层的 connection 会重建，立即应用一次并补一次，避免时序导致镜像/方向丢失
    private func refreshPreviewConnection() {
        applyMirroring()
        updateOverlayFrame()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.applyMirroring()
            self?.updateOverlayFrame()
        }
    }

    // MARK: 拍照

    private func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning, !self.isCapturing else { return }
            guard let connection = self.photoOutput.connection(with: .video) else { return }

            self.isCapturing = true

            // 自拍时让照片和预览保持一致（都是镜像的）
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = self.isFront
            }
            if #available(iOS 17.0, *) {
                if connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                }
            } else if connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }

            let settings = AVCapturePhotoSettings()
            settings.flashMode = .off
            if self.photoOutput.maxPhotoQualityPrioritization == .quality {
                settings.photoQualityPrioritization = .quality
            }

            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func saveToLibrary(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self?.showHint("没有相册写入权限，请在设置中允许")
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                DispatchQueue.main.async {
                    self?.showHint(success ? "已保存到相册" : "保存失败，请稍后重试")
                }
            }
        }
    }

    // MARK: 会话开停

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning, self.isSessionConfigured else { return }
            self.session.startRunning()
        }
    }

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillResignActive),
                           name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func appWillResignActive() {
        stopSession()
    }

    @objc private func appDidBecomeActive() {
        startSession()
    }
}

// MARK: - 拍照回调

extension CameraViewController: AVCapturePhotoCaptureDelegate {

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        sessionQueue.async { [weak self] in
            self?.isCapturing = false
        }

        if let error = error {
            DispatchQueue.main.async {
                self.showHint("拍摄失败：\(error.localizedDescription)")
            }
            return
        }

        guard let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else {
            DispatchQueue.main.async {
                self.showHint("照片处理失败")
            }
            return
        }

        saveToLibrary(image)
    }
}
