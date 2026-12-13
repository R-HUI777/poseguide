import SwiftUI
import UIKit
import AVFoundation

@main
struct PoseGuideApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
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

final class CameraViewController: UIViewController {

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isFront = true
    private var aiOn = false

    private let gridLayer = CAShapeLayer()
    private let aiButton = UIButton(type: .system)
    private let flipButton = UIButton(type: .system)
    private let hintLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black
        setupPreview()
        setupGrid()
        setupUI()
        requestCameraAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
        gridLayer.frame = view.bounds
        updateGridPath()
    }

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = view.bounds
        view.layer.insertSublayer(previewLayer, at: 0)
    }

    private func setupGrid() {
        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
        gridLayer.lineWidth = 1
        gridLayer.lineDashPattern = [6, 5]
        gridLayer.fillColor = nil
        gridLayer.isHidden = true
        previewLayer.addSublayer(gridLayer)
    }

    private func updateGridPath() {
        let w = view.bounds.width
        let h = view.bounds.height
        let path = UIBezierPath()
        for i in 1..<3 {
            let x = w * CGFloat(i) / 3
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: h))
            let y = h * CGFloat(i) / 3
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: w, y: y))
        }
        gridLayer.path = path.cgPath
    }

    private func setupUI() {
        aiButton.setTitle("✦ AI构图", for: .normal)
        style(aiButton)
        aiButton.addTarget(self, action: #selector(toggleAI), for: .touchUpInside)

        flipButton.setTitle("翻转镜头", for: .normal)
        style(flipButton)
        flipButton.addTarget(self, action: #selector(flip), for: .touchUpInside)

        hintLabel.text = "点「AI构图」开始引导"
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        hintLabel.layer.cornerRadius = 10
        hintLabel.clipsToBounds = true

        aiButton.translatesAutoresizingMaskIntoConstraints = false
        flipButton.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(aiButton)
        view.addSubview(flipButton)
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            flipButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            flipButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            flipButton.widthAnchor.constraint(equalToConstant: 132),
            flipButton.heightAnchor.constraint(equalToConstant: 46),

            aiButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            aiButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            aiButton.widthAnchor.constraint(equalToConstant: 132),
            aiButton.heightAnchor.constraint(equalToConstant: 46),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            hintLabel.widthAnchor.constraint(equalToConstant: 250),
            hintLabel.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func style(_ button: UIButton) {
        button.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        button.layer.cornerRadius = 23
    }

    @objc private func toggleAI() {
        aiOn.toggle()
        gridLayer.isHidden = !aiOn
        aiButton.backgroundColor = aiOn
            ? UIColor.systemGreen.withAlphaComponent(0.85)
            : UIColor.black.withAlphaComponent(0.55)
        hintLabel.text = aiOn ? "把主体对准三分线和交叉点" : "点「AI构图」开始引导"
    }

    @objc private func flip() {
        isFront.toggle()
        reconfigureCamera()
    }

    private func requestCameraAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            reconfigureCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.reconfigureCamera()
                }
            }
        default:
            hintLabel.text = "请在设置中允许使用相机"
        }
    }

    private func reconfigureCamera() {
        let position: AVCaptureDevice.Position = isFront ? .front : .back
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return
        }
        session.beginConfiguration()
        if let current = currentInput {
            session.removeInput(current)
        }
        if session.canAddInput(input) {
            session.addInput(input)
            currentInput = input
        }
        session.commitConfiguration()

        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.isVideoMirroring = isFront
        }

        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.startRunning()
            }
        }
    }
}
