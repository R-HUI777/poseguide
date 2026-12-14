import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion
import Foundation

// MARK: - 崩溃自诊断：崩溃原因落盘，下次启动红字显示，便于一次性定位
final class CrashLogger {
    static let shared = CrashLogger()
    private let fileURL: URL
    private let defaultsKey = "poseguide.last.crash"

    private init() {
        let dirs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        fileURL = (dirs.first ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("last_crash.txt", isDirectory: false)
    }

    func install() {
        // 只捕获 Objective-C 异常。signal 捕获器在部分 TrollStore 环境会干扰启动，已移除。
        NSSetUncaughtExceptionHandler { ex in
            let reason = ex.reason ?? "未知异常"
            let top = ex.callStackSymbols.prefix(10).joined(separator: "\n")
            CrashLogger.shared.write("原因: \(reason)\n调用栈:\n\(top)")
        }
    }

    fileprivate func write(_ text: String) {
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
        UserDefaults.standard.set(String(text.prefix(240)), forKey: defaultsKey)
    }

    func consume() -> String? {
        var msg: String?
        if let s = try? String(contentsOf: fileURL, encoding: .utf8), !s.isEmpty {
            msg = s
        } else if let s = UserDefaults.standard.string(forKey: defaultsKey) {
            msg = s
        }
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        return msg
    }
}

// MARK: - App 入口

@main
struct PoseGuideApp: App {
    init() {
        CrashLogger.shared.install()
    }
    var body: some Scene {
        WindowGroup {
            DiagnosticView()
        }
    }
}

/// 诊断首页：先确认 App 本身能启动；点按钮才进相机，崩溃原因回首页可见
struct DiagnosticView: View {
    @State private var crashText: String? = nil
    @State private var showCamera = false

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.09).ignoresSafeArea(.all)
            VStack(spacing: 18) {
                Text("构图教练").font(.largeTitle).fontWeight(.bold).foregroundColor(.white)
                Text("诊断模式 · 点下面按钮进相机").font(.subheadline).foregroundColor(.gray)

                if let t = crashText {
                    ScrollView {
                        Text("上次闪退原因：\n\(t)")
                            .font(.caption).foregroundColor(.red)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(10)
                    }
                    .frame(maxHeight: 220)
                }

                Button {
                    showCamera = true
                } label: {
                    Text("打开相机")
                        .font(.headline).foregroundColor(.white)
                        .padding(.horizontal, 36).padding(.vertical, 14)
                        .background(Color(red: 1.0, green: 0.42, blue: 0.62))
                        .cornerRadius(24)
                }
                .fullScreenCover(isPresented: $showCamera) {
                    CameraView().ignoresSafeArea()
                }

                Text("闪退后重开这个页面，会显示上次崩溃原因。截图发我。")
                    .font(.caption).foregroundColor(.gray)
                    .multilineTextAlignment(.center).padding(.horizontal)
            }
            .padding()
        }
        .onAppear { crashText = CrashLogger.shared.consume() }
    }
}

struct CameraView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CameraViewController {
        return CameraViewController()
    }
    func updateUIViewController(_ uiViewController: CameraViewController, context: Context) {
    }
}

// MARK: - 数据模型

/// 场景模式（对齐炅图：照片 / 人像 / 风景）
enum SceneMode: Int {
    case photo = 0      // 照片（通用主体：显著性）
    case portrait = 1   // 人像
    case scene = 2      // 风景
}

/// 引导结果：炅图式"移动画面对准主体 3/4"分步引导
struct GuideResult {
    var step = 1            // 当前步骤 1~4
    var title = ""          // 教程主标题
    var desc = ""           // 副描述
    var ready = false       // 是否到位（准星进圈）
    var subject: CGPoint = CGPoint(x: 0.5, y: 0.5)   // 主体上的目标圈中心(归一化,左上原点)
    var subjectRect: CGRect? = nil
    var hasSubject = false
}

// MARK: - 炅图式构图绘制层：中央固定准星 + 主体目标圈

final class CompositionOverlayView: UIView {
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    var sceneMode: SceneMode = .portrait
    var aiOn = false
    var result = GuideResult()

    private let amber = UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1)
    private let greenC = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame); commonInit()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder); commonInit()
    }
    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    /// 归一化(左上原点) -> 视图坐标，走 previewLayer 换算；session 未就绪时安全回退
    private func viewPoint(_ n: CGPoint) -> CGPoint {
        let fallback = CGPoint(x: n.x * bounds.width, y: n.y * bounds.height)
        guard let layer = previewLayer else { return fallback }
        let px = min(max(n.x, 0.001), 0.999)
        let py = min(max(n.y, 0.001), 0.999)
        let r = layer.layerRectConverted(fromMetadataOutputRect: CGRect(x: px, y: py, width: 0.0005, height: 0.0005))
        guard r.width > 0, r.height > 0 else { return fallback }
        return r.origin
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.clear(bounds)
        let w = bounds.width, h = bounds.height
        guard w > 1, h > 1 else { return }

        let tl = viewPoint(CGPoint(x: 0, y: 0))
        let br = viewPoint(CGPoint(x: 1, y: 1))
        let frameRect = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)

        guard aiOn else { return }

        // 1) 成像框
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1)
        ctx.addRect(frameRect); ctx.strokePath()
        ctx.restoreGState()

        // 2) 屏幕中央固定准星（炅图核心）
        drawReticle(ctx, frameRect)

        // 3) 主体目标圈（移动对准的靶心）
        if result.hasSubject {
            let center = viewPoint(result.subject)
            let ready = result.ready
            let radius: CGFloat = max(36, min(58, frameRect.width * 0.09))
            drawTargetRing(ctx, center, ready: ready, radius: radius)
            if !ready {
                drawMoveHint(ctx, from: center, to: CGPoint(x: frameRect.midX, y: frameRect.midY), radius: radius)
            }
        }
    }

    /// 中央固定准星：十字 + 中心点
    private func drawReticle(_ ctx: CGContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: c.x - 22, y: c.y)); p.addLine(to: CGPoint(x: c.x - 8, y: c.y))
        p.move(to: CGPoint(x: c.x + 8, y: c.y)); p.addLine(to: CGPoint(x: c.x + 22, y: c.y))
        p.move(to: CGPoint(x: c.x, y: c.y - 22)); p.addLine(to: CGPoint(x: c.x, y: c.y - 8))
        p.move(to: CGPoint(x: c.x, y: c.y + 8)); p.addLine(to: CGPoint(x: c.x, y: c.y + 22))
        ctx.addPath(p.cgPath); ctx.strokePath()
        ctx.setFillColor(pink.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5))
        ctx.restoreGState()
    }

    /// 主体目标圈：虚线圈，到位变绿实线+勾
    private func drawTargetRing(_ ctx: CGContext, _ center: CGPoint, ready: Bool, radius: CGFloat) {
        ctx.saveGState()
        let color = ready ? greenC : amber
        ctx.setLineWidth(ready ? 3.5 : 2.5)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineDash(phase: 0, lengths: ready ? [] : [9, 7])
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
        let k = radius * 0.30
        let p = UIBezierPath()
        p.move(to: CGPoint(x: center.x - k, y: center.y)); p.addLine(to: CGPoint(x: center.x + k, y: center.y))
        p.move(to: CGPoint(x: center.x, y: center.y - k)); p.addLine(to: CGPoint(x: center.x, y: center.y + k))
        ctx.addPath(p.cgPath); ctx.strokePath()
        if ready {
            let cx = center.x + radius * 0.78, cy = center.y - radius * 0.78
            ctx.setLineWidth(3)
            ctx.setStrokeColor(greenC.cgColor)
            let q = UIBezierPath()
            q.move(to: CGPoint(x: cx - 8, y: cy))
            q.addLine(to: CGPoint(x: cx - 2, y: cy + 6))
            q.addLine(to: CGPoint(x: cx + 9, y: cy - 7))
            ctx.addPath(q.cgPath); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 从目标圈指向中央准星的虚线箭头（提示往哪挪手机）
    private func drawMoveHint(_ ctx: CGContext, from start: CGPoint, to end: CGPoint, radius: CGFloat) {
        let dx = end.x - start.x, dy = end.y - start.y
        let dist = sqrt(dx*dx + dy*dy)
        guard dist > radius + 14 else { return }
        let ux = dx / dist, uy = dy / dist
        let sx = start.x + ux * (radius + 6), sy = start.y + uy * (radius + 6)
        let ex = end.x - ux * 12, ey = end.y - uy * 12
        ctx.saveGState()
        ctx.setStrokeColor(amber.withAlphaComponent(0.9).cgColor)
        ctx.setFillColor(amber.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2); ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [7, 6])
        ctx.move(to: CGPoint(x: sx, y: sy)); ctx.addLine(to: CGPoint(x: ex, y: ey)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let ah: CGFloat = 14
        let ang = atan2(ey - sy, ex - sx)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: ex, y: ey))
        p.addLine(to: CGPoint(x: ex - ah*cos(ang-0.5), y: ey - ah*sin(ang-0.5)))
        p.addLine(to: CGPoint(x: ex - ah*cos(ang+0.5), y: ey - ah*sin(ang+0.5)))
        p.close(); ctx.addPath(p.cgPath); ctx.fillPath()
        ctx.restoreGState()
    }
}

// MARK: - 出片编辑页（尺寸裁剪 + 参数水印）

enum OutputRatio: Int, CaseIterable {
    case original = 0
    case r3x4 = 1
    case r1x1 = 2
    case r9x16 = 3

    var label: String {
        switch self {
        case .original: return "原图"
        case .r3x4: return "3:4"
        case .r1x1: return "1:1"
        case .r9x16: return "9:16"
        }
    }
    var value: CGFloat? {
        switch self {
        case .original: return nil
        case .r3x4: return 3.0/4.0
        case .r1x1: return 1.0
        case .r9x16: return 9.0/16.0
        }
    }
}

/// 离屏渲染：按比例居中裁剪 + 可选参数水印（纯 CoreGraphics，iOS15 兼容）
private func renderOutput(_ image: UIImage, ratio: OutputRatio, watermark: Bool) -> UIImage {
    var img = image
    if let r = ratio.value {
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0 else { return img }
        var nw = w, nh = h
        if w / h > r { nw = h * r } else { nh = w / r }
        let x = (w - nw) / 2, y = (h - nh) / 2
        let crop = CGRect(x: x * img.scale, y: y * img.scale, width: nw * img.scale, height: nh * img.scale)
        if let cg = img.cgImage?.cropping(to: crop) {
            img = UIImage(cgImage: cg, scale: img.scale, orientation: img.imageOrientation)
        }
    }
    if !watermark { return img }

    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = img.scale
    let renderer = UIGraphicsImageRenderer(size: img.size, format: fmt)
    return renderer.image { _ in
        img.draw(in: CGRect(origin: .zero, size: img.size))
        let w = img.size.width, h = img.size.height
        let pad: CGFloat = max(12, w * 0.03)
        let fontSize: CGFloat = max(13, w * 0.032)
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd HH:mm"
        let dateStr = dateFmt.string(from: Date())
        let device = UIDevice.current.model
        let lines = [dateStr, "\(device) · 构图教练"]

        UIColor.black.withAlphaComponent(0.35).setFill()
        let boxH = fontSize * CGFloat(lines.count + 1)
        UIRectFill(CGRect(x: 0, y: h - boxH, width: w, height: boxH))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: UIColor.white
        ]
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: pad, y: h - boxH + pad + CGFloat(i) * (fontSize + 4)), withAttributes: attrs)
        }
    }
}

struct EditView: View {
    let source: UIImage
    var onSave: (UIImage) -> Void
    var onCancel: () -> Void

    @State private var ratio: OutputRatio = .original
    @State private var watermark = true

    private var preview: UIImage {
        renderOutput(source, ratio: ratio, watermark: watermark)
    }

    var body: some View {
        ZStack {
            Color.black.edgesIgnoringSafeArea(.all)
            VStack(spacing: 0) {
                HStack {
                    Button("重拍") { onCancel() }.foregroundColor(.white)
                    Spacer()
                    Text("出片").foregroundColor(.white).font(.headline)
                    Spacer()
                    Button("保存") { onSave(renderOutput(source, ratio: ratio, watermark: watermark)) }
                        .foregroundColor(Color(red: 0.29, green: 0.88, blue: 0.54))
                }
                .padding()

                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal)

                HStack(spacing: 10) {
                    ForEach(OutputRatio.allCases, id: \.rawValue) { r in
                        Button(r.label) { ratio = r }
                            .foregroundColor(ratio == r ? .black : .white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(ratio == r ? Color(red: 1.0, green: 0.78, blue: 0.34) : Color.white.opacity(0.15))
                            .cornerRadius(16)
                    }
                }
                .padding(.top, 12)

                Toggle("参数水印", isOn: $watermark)
                    .foregroundColor(.white)
                    .padding()
            }
        }
    }
}

// MARK: - 相机控制器

final class CameraViewController: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.h.goutu.session")
    private let videoQueue = DispatchQueue(label: "com.h.goutu.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private lazy var poseRequest = VNDetectHumanBodyPoseRequest()
    private lazy var saliencyRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
    private lazy var motionManager = CMMotionManager()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var isCapturing = false
    private var frameCounter = 0

    private var isFront = true
    private var sceneMode: SceneMode = .portrait
    private var aiActive = true
    private var deviceTilt: CGFloat = 0

    // 界面
    private let overlayView = CompositionOverlayView()
    private let flashView = UIView()
    private let tutorialCard = UIView()
    private let stepLabel = UILabel()
    private let titleLabel = UILabel()
    private let descLabel = UILabel()
    private let hintLabel = UILabel()
    private let crashBanner = UILabel()

    private let aiButton = UIButton(type: .system)
    private let modeButton = UIButton(type: .system)
    private let flipButton = UIButton(type: .system)
    private let shutterButton = UIButton(type: .custom)
    private var hintWork: DispatchWorkItem?

    private let green = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupPreview()
        setupUI()
        observeLife()
        // 相机请求延后一帧，避免在视图尚未完成布局时访问硬件
        DispatchQueue.main.async { [weak self] in self?.requestCamera() }
        // 陀螺仪延后启动，且完全隔离，失败不影响取景
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.startMotion() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        overlayView.frame = view.bounds
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        if motionManager.isDeviceMotionActive { motionManager.stopDeviceMotionUpdates() }
    }

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = view.bounds
        view.layer.insertSublayer(previewLayer, at: 0)
        overlayView.previewLayer = previewLayer
    }

    // MARK: 界面（炅图风格）

    private func setupUI() {
        overlayView.frame = view.bounds
        view.addSubview(overlayView)

        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        // 顶部教程卡："移动画面对准主体 3/4"
        tutorialCard.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        tutorialCard.layer.cornerRadius = 14
        view.addSubview(tutorialCard)

        stepLabel.font = UIFont.boldSystemFont(ofSize: 13)
        stepLabel.textColor = pink
        stepLabel.textAlignment = .center
        tutorialCard.addSubview(stepLabel)

        titleLabel.font = UIFont.boldSystemFont(ofSize: 17)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        tutorialCard.addSubview(titleLabel)

        descLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        descLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        descLabel.textAlignment = .center
        descLabel.numberOfLines = 2
        tutorialCard.addSubview(descLabel)

        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)

        aiButton.setTitle("✦ 人像构图", for: .normal)
        modeButton.setTitle("👤 人像", for: .normal)
        flipButton.setTitle("🔄 翻转", for: .normal)

        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 5
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)

        let allViews: [UIView] = [tutorialCard, stepLabel, titleLabel, descLabel, hintLabel,
                                  aiButton, modeButton, flipButton, shutterButton]
        allViews.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        NSLayoutConstraint.activate([
            tutorialCard.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            tutorialCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            tutorialCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            stepLabel.topAnchor.constraint(equalTo: tutorialCard.topAnchor, constant: 12),
            stepLabel.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            stepLabel.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),

            titleLabel.topAnchor.constraint(equalTo: stepLabel.bottomAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),

            descLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            descLabel.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            descLabel.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),
            descLabel.bottomAnchor.constraint(equalTo: tutorialCard.bottomAnchor, constant: -12),

            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -22),
            shutterButton.widthAnchor.constraint(equalToConstant: 76),
            shutterButton.heightAnchor.constraint(equalToConstant: 76),

            hintLabel.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -70),
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            flipButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            flipButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
            flipButton.widthAnchor.constraint(equalToConstant: 84),
            flipButton.heightAnchor.constraint(equalToConstant: 40),

            modeButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            modeButton.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -18),
            modeButton.widthAnchor.constraint(equalToConstant: 90),
            modeButton.heightAnchor.constraint(equalToConstant: 40),

            aiButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            aiButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
            aiButton.widthAnchor.constraint(equalToConstant: 108),
            aiButton.heightAnchor.constraint(equalToConstant: 40)
        ])

        // 三个 chip 的样式（约束已在上方统一激活，避免自动布局冲突）
        chip(aiButton, active: false)
        chip(modeButton, active: false)
        chip(flipButton, active: false)

        aiButton.addTarget(self, action: #selector(toggleAI), for: .touchUpInside)
        modeButton.addTarget(self, action: #selector(toggleMode), for: .touchUpInside)
        flipButton.addTarget(self, action: #selector(flip), for: .touchUpInside)

        refreshChips()
        refreshTutorial()
        overlayView.aiOn = aiActive

        showCrashBannerIfNeeded()
    }

    /// 若上次崩溃过，红字显示原因，用户截图即可定位
    private func showCrashBannerIfNeeded() {
        guard let crash = CrashLogger.shared.consume() else { return }
        crashBanner.translatesAutoresizingMaskIntoConstraints = false
        crashBanner.numberOfLines = 0
        crashBanner.backgroundColor = UIColor(red: 0.85, green: 0.12, blue: 0.12, alpha: 0.92)
        crashBanner.textColor = .white
        crashBanner.font = UIFont.systemFont(ofSize: 11, weight: .medium)
        crashBanner.textAlignment = .left
        crashBanner.text = "⚠️ 上次闪退原因（点此关闭，截图发我）\n" + String(crash.prefix(500))
        crashBanner.isUserInteractionEnabled = true
        crashBanner.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(hideCrashBanner)))
        view.addSubview(crashBanner)
        NSLayoutConstraint.activate([
            crashBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            crashBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            crashBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12)
        ])
    }
    @objc private func hideCrashBanner() { crashBanner.removeFromSuperview() }

    private func chip(_ b: UIButton, active: Bool) {
        b.backgroundColor = active ? pink.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.5)
        b.setTitleColor(active ? .black : .white, for: .normal)
        b.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        b.layer.cornerRadius = 19
        b.clipsToBounds = true
    }

    private func refreshChips() {
        aiButton.backgroundColor = aiActive ? pink.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.5)
        aiButton.setTitleColor(aiActive ? .black : .white, for: .normal)
        aiButton.setTitle(aiActive ? "✦ 引导中" : "✦ 人像构图", for: .normal)
        modeButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        let names = ["📷 照片", "👤 人像", "🏞 风景"]
        modeButton.setTitle(names[sceneMode.rawValue], for: .normal)
        flipButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    }

    // MARK: 交互

    @objc private func toggleAI() {
        aiActive = !aiActive
        overlayView.aiOn = aiActive
        if !aiActive { overlayView.result = GuideResult() }
        refreshChips()
        refreshTutorial()
        overlayView.setNeedsDisplay()
    }

    @objc private func toggleMode() {
        sceneMode = SceneMode(rawValue: (sceneMode.rawValue + 1) % 3) ?? .photo
        overlayView.sceneMode = sceneMode
        overlayView.result = GuideResult()
        refreshChips()
        refreshTutorial()
        overlayView.setNeedsDisplay()
    }

    @objc private func flip() {
        isFront = !isFront
        reconfigureCamera()
    }

    @objc private func shutterDown() {
        UIView.animate(withDuration: 0.12) { self.shutterButton.transform = CGAffineTransform(scaleX: 0.88, y: 0.88) }
    }
    @objc private func shutterUp() {
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.5) {
            self.shutterButton.transform = .identity
        }
    }
    @objc private func shutterTapped() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        flashView.alpha = 0.9
        UIView.animate(withDuration: 0.3) { self.flashView.alpha = 0 }
        capturePhoto()
    }

    private func showHint(_ text: String) {
        hintWork?.cancel()
        hintLabel.text = text
        hintLabel.alpha = 1
        let item = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.hintLabel.alpha = 0 }
        }
        hintWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    private func refreshTutorial() {
        if !aiActive {
            stepLabel.text = "准备"
            titleLabel.text = "点「人像构图」开始"
            descLabel.text = "开启后移动手机，让准星进入主体圈"
            return
        }
        switch sceneMode {
        case .photo:
            stepLabel.text = "照片 · 对准主体"
            titleLabel.text = "移动画面对准主体"
            descLabel.text = "转动手机，让中央准星进入主体圈"
        case .portrait:
            stepLabel.text = "人像 · 对准主体"
            titleLabel.text = "移动画面对准主体"
            descLabel.text = "转动手机，让中央准星进入人物圈"
        case .scene:
            stepLabel.text = "风景 · 摆平对齐"
            titleLabel.text = "摆平手机对齐地平线"
            descLabel.text = "保持水平，让地平线贴合辅助线"
        }
    }

    // MARK: 相机配置

    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: reconfigureCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                if ok { self?.reconfigureCamera() }
            }
        default:
            showHint("请在设置中允许使用相机")
        }
    }

    private func reconfigureCamera() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let pos: AVCaptureDevice.Position = self.isFront ? .front : .back
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: pos),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }

            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            if !self.isConfigured {
                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    if #available(iOS 13.0, *) {
                        self.photoOutput.maxPhotoQualityPrioritization = .balanced
                    }
                }
                if self.session.canAddOutput(self.videoOutput) {
                    self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    self.videoOutput.alwaysDiscardsLateVideoFrames = true
                    self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                    self.session.addOutput(self.videoOutput)
                }
                self.isConfigured = true
            }

            if let cur = self.currentInput { self.session.removeInput(cur) }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.currentInput = input
            }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.session.isRunning && self.isConfigured { self.session.startRunning() }
        }
    }

    private func observeLife() {
        NotificationCenter.default.addObserver(self, selector: #selector(appResign), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    @objc private func appResign() { stopSession() }
    @objc private func appActive() { startSession() }

    // MARK: - 逐帧检测

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard aiActive else { return }
        frameCounter += 1
        if frameCounter % 3 != 0 { return }

        switch sceneMode {
        case .photo: detectPhoto(sampleBuffer)
        case .portrait: detectPortrait(sampleBuffer)
        case .scene: detectScene()
        }
    }

    private func publish(_ r: GuideResult) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.overlayView.result = r
            self.overlayView.setNeedsDisplay()
            self.stepLabel.text = "\(self.stepName()) \(r.step)/4"
            self.stepLabel.textColor = r.ready ? self.green : self.pink
            self.titleLabel.text = r.title
            self.descLabel.text = r.desc
        }
    }

    private func stepName() -> String {
        switch sceneMode {
        case .photo: return "对准主体"
        case .portrait: return "对准主体"
        case .scene: return "摆平对齐"
        }
    }

    /// 准星进圈判定：主体点与画面中心的归一化距离
    private func makeResult(subject: CGPoint, hasSubject: Bool, extraGood: Bool, rect: CGRect? = nil) -> GuideResult {
        var r = GuideResult()
        r.hasSubject = hasSubject
        r.subject = subject
        r.subjectRect = rect
        guard hasSubject else {
            r.step = 1
            r.title = "找到主体"
            r.desc = "让主体进入画面，AI 正在识别"
            return r
        }
        let dx = subject.x - 0.5, dy = subject.y - 0.5
        let dist = sqrt(dx*dx + dy*dy)
        let inRing = dist < 0.10

        if inRing && extraGood {
            r.step = 4; r.ready = true
            r.title = "✓ 到位，可以拍"
            r.desc = "准星已进圈，保持住按快门"
        } else if inRing {
            r.step = 3
            r.title = "准星已进圈"
            r.desc = descForNear()
        } else {
            r.step = 2
            r.title = "移动画面对准主体"
            r.desc = "转动手机，让中央准星进入圆圈"
        }
        return r
    }

    private func descForNear() -> String {
        switch sceneMode {
        case .photo: return "主体已居中，构图稳定即可拍"
        case .portrait: return "人物已居中，保持距离再拍"
        case .scene: return "已摆平，对齐地平线即可拍"
        }
    }

    // 照片/通用：显著性主体
    private func detectPhoto(_ sb: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        do { try handler.perform([saliencyRequest]) } catch { return }
        guard let obs = saliencyRequest.results?.first as? VNSaliencyImageObservation,
              let obj = obs.salientObjects?.first else {
            publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
            return
        }
        let bb = obj.boundingBox
        let center = CGPoint(x: bb.midX, y: 1 - bb.midY)  // Vision 左下 -> 左上
        let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
        let area = bb.width * bb.height
        let goodSize = area > 0.08 && area < 0.7
        publish(makeResult(subject: center, hasSubject: true, extraGood: goodSize, rect: rect))
    }

    // 人像：Vision 姿态，圈套在髋中心
    private func detectPortrait(_ sb: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        do { try handler.perform([poseRequest]) } catch { return }
        guard let obs = poseRequest.results?.first as? VNHumanBodyPoseObservation,
              let dict = try? obs.recognizedPoints(.all) else {
            publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
            return
        }
        func pt(_ n: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let p = dict[n], p.confidence > 0.2 else { return nil }
            return CGPoint(x: p.location.x, y: 1 - p.location.y)
        }
        guard let lh = pt(.leftHip), let rh = pt(.rightHip), let nose = pt(.nose) else {
            publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
            return
        }
        let hip = CGPoint(x: (lh.x + rh.x)/2, y: (lh.y + rh.y)/2)
        let bodyH = hip.y - nose.y
        let goodDist = bodyH > 0.18 && bodyH < 0.55
        publish(makeResult(subject: hip, hasSubject: true, extraGood: goodDist))
    }

    // 风景：重力摆平
    private func detectScene() {
        let flat = abs(deviceTilt) <= 3
        var r = GuideResult()
        r.hasSubject = true
        r.subject = CGPoint(x: 0.5, y: 1.0/3)
        if flat {
            r.step = 4; r.ready = true
            r.title = "✓ 已摆平，可以拍"
            r.desc = "保持水平按快门"
        } else {
            r.step = 2
            r.title = "摆平手机"
            r.desc = deviceTilt > 0 ? "画面右低，向左转动手机" : "画面左低，向右转动手机"
        }
        publish(r)
    }

    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self = self, let motion = m else { return }
            let g = motion.gravity
            let rad = atan2(Double(g.x), Double(-g.y))
            self.deviceTilt = CGFloat(rad * 180.0 / Double.pi)
        }
    }

    // MARK: 拍照（防闪退：不设 flashMode、不强制最高画质）

    private func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning, !self.isCapturing else { return }
            self.isCapturing = true
            self.photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        sessionQueue.async { [weak self] in self?.isCapturing = false }
        if let error = error {
            DispatchQueue.main.async { self.showHint("拍摄失败：\(error.localizedDescription)") }
            return
        }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            DispatchQueue.main.async { self.showHint("照片处理失败") }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let edit = UIHostingController(rootView: EditView(
                source: image,
                onSave: { [weak self] finalImg in
                    guard let self = self else { return }
                    UIImageWriteToSavedPhotosAlbum(finalImg, self, #selector(self.imageSaved(_:didFinishSavingWithError:contextInfo:)), nil)
                },
                onCancel: { [weak self] in
                    self?.dismiss(animated: true)
                }
            ))
            edit.modalPresentationStyle = .fullScreen
            self.present(edit, animated: true)
        }
    }

    @objc private func imageSaved(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        DispatchQueue.main.async { [weak self] in
            self?.dismiss(animated: true) {
                self?.showHint(error == nil ? "✓ 已保存到相册" : "没有相册权限，请在设置中允许")
            }
        }
    }
}
