import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion
import CoreImage

// MARK: - Bundle 图片加载：按 App 包内绝对路径直接读 JPEG，绕开资源名索引在真机失效导致黑框
func loadBundledImage(_ name: String) -> UIImage? {
    let base = (name as NSString).deletingPathExtension
    var candidates: [String] = []
    if let p = Bundle.main.path(forResource: base, ofType: "jpg") { candidates.append(p) }
    candidates.append(Bundle.main.bundlePath + "/" + base + ".jpg")
    candidates.append(Bundle.main.bundlePath + "/res/" + base + ".jpg")
    if let p = Bundle.main.path(forResource: base, ofType: "jpg", inDirectory: "res") { candidates.append(p) }
    for p in candidates where FileManager.default.fileExists(atPath: p) {
        if let img = UIImage(contentsOfFile: p) { return img }
    }
    return UIImage(named: base) ?? UIImage(named: base + ".jpg")
}

struct BundledPhoto: View {
    let name: String
    @ViewBuilder var body: some View {
        if let img = loadBundledImage(name) {
            Image(uiImage: img).resizable()
        } else {
            Color.white.opacity(0.1)
        }
    }
}

// MARK: - 启动守卫：正常直接进相机；若上次进相机时崩溃，下次自动进诊断页显示原因
/// 在相机真正稳定后清除"启动中"标记；崩溃则标记残留，下次据此进诊断页。
final class LaunchGuard {
    static let shared = LaunchGuard()
    private let kLaunching = "poseguide.launch.inprogress.v1"
    private let kCrash = "poseguide.crash.reason.v1"

    var crashedLastTime: Bool {
        UserDefaults.standard.object(forKey: kLaunching) != nil
    }
    func markLaunching() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: kLaunching)
        UserDefaults.standard.synchronize()
    }
    func markStable() {
        UserDefaults.standard.removeObject(forKey: kLaunching)
        UserDefaults.standard.synchronize()
    }
    func installCrashHandler() {
        NSSetUncaughtExceptionHandler { ex in
            let reason = ex.reason ?? "未知异常"
            let top = ex.callStackSymbols.prefix(6).joined(separator: "\n")
            UserDefaults.standard.set("\(reason)\n\(top)", forKey: "poseguide.crash.reason.v1")
            UserDefaults.standard.synchronize()
        }
    }
    func consumeCrash() -> String? {
        let s = UserDefaults.standard.string(forKey: kCrash)
        UserDefaults.standard.removeObject(forKey: kCrash)
        UserDefaults.standard.synchronize()
        return s
    }
}

// MARK: - 自动更新：查 GitHub Releases，发现新版弹提示，点一下交巨魔安装
private let UPDATE_REPO = "R-HUI777/poseguide"
private let APP_VERSION = 31   // 当前版本号（workflow 编译时会注入为 run_number）

struct UpdateInfo {
    let version: Int
    let tag: String
    let ipaURL: String
}

final class UpdateChecker {
    static let shared = UpdateChecker()

    func checkLatest(completion: @escaping (UpdateInfo?) -> Void) {
        let api = "https://api.github.com/repos/\(UPDATE_REPO)/releases/latest"
        guard let url = URL(string: api) else { completion(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, response, _ in
            guard let data = data,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let tag = json["tag_name"] as? String else { completion(nil); return }
            let digits = tag.filter { $0.isNumber }
            guard let remote = Int(digits), remote > APP_VERSION else { completion(nil); return }
            let assets = json["assets"] as? [[String: Any]] ?? []
            var ipaURL: String? = nil
            for a in assets {
                if let name = a["name"] as? String, name.lowercased().hasSuffix(".ipa"),
                   let dl = a["browser_download_url"] as? String {
                    ipaURL = dl; break
                }
            }
            guard let ipa = ipaURL else { completion(nil); return }
            completion(UpdateInfo(version: remote, tag: tag, ipaURL: ipa))
        }.resume()
    }

    func install(_ info: UpdateInfo) {
        guard let encoded = info.ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "apple-magnifier://install?url=\(encoded)") else { return }
        DispatchQueue.main.async { UIApplication.shared.open(url, options: [:]) { _ in } }
    }
}

// MARK: - App 入口：打开即是相机（对齐炅图），无启动期自定义代码
@main
struct PoseGuideApp: App {
    var body: some Scene {
        WindowGroup { AppRoot() }
    }
}

/// 启动路由：首次进摄影师引导页；之后直接进相机；上次崩过则进诊断页
struct AppRoot: View {
    @State private var showCamera = false
    @State private var showIntro = false
    @State private var initMode = 0
    @State private var booted = false

    var body: some View {
        Group {
            if showCamera {
                CameraView(initMode: initMode).ignoresSafeArea()
            } else if showIntro {
                IntroView(onStart: { mode in
                    initMode = mode
                    showIntro = false
                    LaunchGuard.shared.markLaunching()
                    showCamera = true
                })
            } else {
                DiagnosticView(onEnter: {
                    LaunchGuard.shared.markLaunching()
                    showCamera = true
                })
            }
        }
        .onAppear {
            guard !booted else { return }
            booted = true
            if LaunchGuard.shared.crashedLastTime {
                // 上次崩了：停在本页显示原因
            } else if !UserDefaults.standard.bool(forKey: "jiongtu_intro_seen") {
                showIntro = true
            } else {
                LaunchGuard.shared.markLaunching()
                showCamera = true
            }
        }
    }
}

/// 炅图引导页（shot0）：双摄影师 Lumi / Vista + 底部跳过直接构图
struct IntroView: View {
    var onStart: (Int) -> Void
    private let yellow = Color(red: 1.0, green: 0.85, blue: 0.27)
    var body: some View {
        ZStack {
            Color(red: 0.99, green: 0.96, blue: 0.86).ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer(minLength: 20)
                // Logo + 标题
                HStack(spacing: 10) {
                    BundledPhoto(name: "app_logo").scaledToFit().frame(width: 46, height: 46)
                    Text("灵图智能相机").font(.system(size: 26, weight: .bold)).foregroundColor(Color(red: 0.12, green: 0.12, blue: 0.12))
                }
                Text("人像摄影师 Lumi · 风景摄影师 Vista").font(.subheadline).foregroundColor(Color(red: 0.35, green: 0.35, blue: 0.35))
                    .padding(.top, 6)

                // 双摄影师卡片
                VStack(spacing: 12) {
                    Button(action: { UserDefaults.standard.set(true, forKey: "jiongtu_intro_seen"); onStart(0) }) {
                        HStack(spacing: 12) {
                            BundledPhoto(name: "intro_lumi").scaledToFill().frame(width: 76, height: 130).clipped().cornerRadius(12)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("人像构图引导").font(.headline).bold().foregroundColor(.black)
                                Text("Lumi 人像摄影师").font(.caption).foregroundColor(.gray)
                                Text("擅长捕捉人物神态，提供构图姿势参考").font(.caption).foregroundColor(Color(red: 0.4, green: 0.4, blue: 0.4))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12).background(Color.white).cornerRadius(16)
                    }
                    Button(action: { UserDefaults.standard.set(true, forKey: "jiongtu_intro_seen"); onStart(1) }) {
                        HStack(spacing: 12) {
                            BundledPhoto(name: "intro_vista").scaledToFill().frame(width: 76, height: 130).clipped().cornerRadius(12)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("风景构图推荐").font(.headline).bold().foregroundColor(.black)
                                Text("Vista 风景摄影师").font(.caption).foregroundColor(.gray)
                                Text("记录生活，也记录美好 · 长焦选主体引导取景").font(.caption).foregroundColor(Color(red: 0.4, green: 0.4, blue: 0.4))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12).background(Color.white).cornerRadius(16)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 24)

                // 底部四功能说明
                HStack(spacing: 0) {
                    ForEach(["智能构图", "AI美学推荐", "智能滤镜", "一键出片"], id: \.self) { t in
                        Text(t).font(.caption).foregroundColor(Color(red: 0.35, green: 0.35, blue: 0.35))
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 14).padding(.horizontal, 8)
                .background(Color.white).cornerRadius(18)
                .padding(.horizontal, 20).padding(.top, 20)

                Spacer(minLength: 20)

                // 跳过，直接构图（通用构图进相机）
                Button(action: { UserDefaults.standard.set(true, forKey: "jiongtu_intro_seen"); onStart(2) }) {
                    Text("跳过，直接构图").font(.headline).bold().foregroundColor(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(yellow).cornerRadius(24)
                }
                .padding(.horizontal, 24).padding(.bottom, 30)
            }
        }
    }
}

/// 诊断首页：仅在崩溃后自动出现，平时看不到
struct DiagnosticView: View {
    var onEnter: () -> Void
    @State private var crashText: String? = nil

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea(.all)
            VStack(spacing: 18) {
                Text("构图教练").font(.largeTitle).fontWeight(.bold).foregroundColor(.white)
                Text("上次未能正常打开相机").font(.subheadline).foregroundColor(.gray)
                if let t = crashText {
                    ScrollView {
                        Text("崩溃原因（截图发我）：\n\(t)")
                            .font(.caption).foregroundColor(.red).padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.08)).cornerRadius(10)
                    }.frame(maxHeight: 240)
                }
                Button(action: onEnter) {
                    Text("重新进入相机").font(.headline).foregroundColor(.white)
                        .padding(.horizontal, 36).padding(.vertical, 14)
                        .background(Color(red: 1.0, green: 0.42, blue: 0.62)).cornerRadius(24)
                }
            }.padding()
        }
        .onAppear { crashText = LaunchGuard.shared.consumeCrash() }
    }
}

struct CameraView: UIViewControllerRepresentable {
    var initMode: Int = 0
    func makeUIViewController(context: Context) -> CameraViewController {
        let vc = CameraViewController()
        vc.initialComposeMode = initMode
        return vc
    }
    func updateUIViewController(_ uiViewController: CameraViewController, context: Context) {}
}

// MARK: - 数据模型
/// 三种拍摄模式：人像 / 风景 / 物品
enum SceneMode: Int { case portrait = 0, scene = 1, object = 2 }

struct GuideResult {
    var step = 1
    var title = ""
    var desc = ""
    var advice = ""                       // 明确文字引导：往左/右/靠近/后退/可拍
    var ready = false
    var subject: CGPoint = CGPoint(x: 0.5, y: 0.5)   // 平滑后的主体中心
    var subjectBox: CGRect = .zero         // 平滑后的主体框（归一化 0~1）
    var hasSubject = false
    var targetBox: CGRect = .zero          // 推荐构图框（归一化，固定位置）
    var tilt: CGFloat = 0
    var poseJoints: [Int: CGPoint] = [:]
}

private let JOINT_ORDER: [VNHumanBodyPoseObservation.JointName] = [
    .nose, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
    .leftWrist, .rightWrist, .leftHip, .rightHip, .leftKnee,
    .rightKnee, .leftAnkle, .rightAnkle
]
private let SKELETON: [(Int, Int)] = [
    (0, 1), (0, 2), (1, 2), (1, 3), (3, 5), (2, 4), (4, 6),
    (1, 7), (2, 8), (7, 8), (7, 9), (9, 11), (8, 10), (10, 12)
]

// MARK: - 人像背景虚化：Vision 人物分割 + Core Image 合成（模拟本机人像景深）
final class PortraitRenderer {
    static let shared = PortraitRenderer()
    private let ciCtx = CIContext(options: nil)

    /// 同步执行（调用方应在后台线程调用）：人物清晰、背景高斯模糊
    func renderPortrait(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first as? VNPixelBufferObservation else { return nil }
            let source = CIImage(cgImage: cg)
            var mask = CIImage(cvPixelBuffer: obs.pixelBuffer)
            let ms = mask.extent.size
            if ms.width > 0 && ms.height > 0 {
                let sx = source.extent.width / ms.width
                let sy = source.extent.height / ms.height
                mask = mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            }
            // 背景模糊
            let blurred = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16])
            // mask 白=人物用清晰原图，黑=背景用模糊图
            let blended = source.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: blurred,
                kCIInputMaskImageKey: mask
            ])
            guard let outCG = ciCtx.createCGImage(blended, from: source.extent) else { return nil }
            return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
        } catch {
            return nil
        }
    }
}

// MARK: - 拍后构图分析：对静态照片做 Vision 分析，给出角度/位置建议
/// 单条构图建议
struct CompositionTip {
    let icon: String
    let text: String
    let good: Bool
}

/// 分析结论
struct PhotoAnalysis {
    var score: Int = 0                       // 构图评分 0-100
    var grade: String = ""                   // 评级文案
    var tips: [CompositionTip] = []          // 具体建议
    // 叠加标注（归一化坐标，原点左上，y 已翻转成 UIKit 习惯）
    var subjectBoxes: [CGRect] = []
    var faceBoxes: [CGRect] = []
    var hasSubject = false
    var mode: SceneMode = .portrait
    var summary = ""
    var horizonY: CGFloat? = nil             // 风景模式的水平线参考
}

/// 纯 Vision 静态分析器：输入 UIImage + 拍摄模式 + 拍摄时倾角，输出构图诊断
final class CompositionAnalyzer {
    static let shared = CompositionAnalyzer()

    func analyze(_ image: UIImage, mode: SceneMode, tilt: CGFloat) -> PhotoAnalysis {
        var out = PhotoAnalysis()
        out.mode = mode
        let handler = VNImageRequestHandler(cgImage: image.cgImage!, options: [:])

        // 按模式选择请求：人像要脸+人体，物品/风景要显著性
        let faceReq = VNDetectFaceRectanglesRequest()
        let bodyReq = VNDetectHumanBodyPoseRequest()
        let salReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([faceReq, bodyReq, salReq])

        let faces = (faceReq.results as? [VNFaceObservation]) ?? []

        // 归一化矩形：Vision 原点左下 → UIKit 原点左上
        func toUI(_ b: CGRect) -> CGRect {
            CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        out.faceBoxes = faces.map { toUI($0.boundingBox) }

        // 主体框：人像优先脸框，其次人体外接框，最后显著性
        var subjectRects: [CGRect] = out.faceBoxes
        if subjectRects.isEmpty {
            if let obs = bodyReq.results?.first as? VNHumanBodyPoseObservation,
               let pts = try? obs.recognizedPoints(.all) {
                var xs: [CGFloat] = [], ys: [CGFloat] = []
                for (_, p) in pts where p.confidence > 0.3 {
                    xs.append(p.location.x); ys.append(1 - p.location.y)
                }
                if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                    subjectRects = [CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)]
                }
            }
        }
        if subjectRects.isEmpty,
           let sal = salReq.results?.first as? VNSaliencyImageObservation,
           let objs = sal.salientObjects {
            for o in objs.prefix(3) { subjectRects.append(toUI(o.boundingBox)) }
        }
        out.subjectBoxes = subjectRects
        out.hasSubject = !subjectRects.isEmpty

        var tips: [CompositionTip] = []
        var score = 55

        // —— 通用：主体位置与占比 ——
        if let main = subjectRects.first {
            let cx = main.midX, cy = main.midY
            let area = main.width * main.height
            // 水平位置
            if cx < 0.38 {
                tips.append(CompositionTip(icon: "arrow.right", text: "主体偏左：向右挪手机，把主体放到画面右三分之一", good: false))
                score -= 12
            } else if cx > 0.62 {
                tips.append(CompositionTip(icon: "arrow.left", text: "主体偏右：向左挪手机，把主体放到画面左三分之一", good: false))
                score -= 12
            } else {
                tips.append(CompositionTip(icon: "checkmark", text: "主体水平位置不错，接近三分线", good: true))
                score += 8
            }
            // 占比
            if area < 0.06 {
                tips.append(CompositionTip(icon: "plus.magnifyingglass", text: "主体太小：靠近一点，让主体占画面更大比例", good: false))
                score -= 10
            } else if area > 0.55 {
                tips.append(CompositionTip(icon: "minus.magnifyingglass", text: "主体太满：后退半步，四周留出呼吸空间", good: false))
                score -= 8
            } else {
                tips.append(CompositionTip(icon: "checkmark", text: "主体占比合适", good: true))
                score += 6
            }
        } else {
            tips.append(CompositionTip(icon: "viewfinder", text: "没识别到清晰主体：找个明确对象，靠近并对准它再拍", good: false))
            score -= 20
        }

        // —— 按模式给专业建议 ——
        switch mode {
        case .portrait:
            if faces.isEmpty {
                tips.append(CompositionTip(icon: "person.crop.square", text: "人像模式没看到脸：让人物正对镜头，拍半身更稳", good: false))
                score -= 8
            } else {
                tips.append(CompositionTip(icon: "person.fill", text: "检测到 \(faces.count) 张人脸，眼睛尽量落在上三分之一线", good: true))
                score += 5
            }
        case .scene:
            // 风景：地平线水平最重要
            if abs(tilt) > 4 {
                let dir = tilt > 0 ? "顺时针" : "逆时针"
                tips.append(CompositionTip(icon: "rotate.left", text: "画面歪了约 \(Int(abs(tilt)))°：把手机\(dir)方向摆平", good: false))
                score -= 12
            } else {
                tips.append(CompositionTip(icon: "checkmark", text: "画面水平，地平线很稳", good: true))
                score += 8
            }
            out.horizonY = 0.62
            tips.append(CompositionTip(icon: "square.grid.2x2", text: "风景把地平线放在下三分之一，天空/地面更均衡", good: true))
        case .object:
            if let main = subjectRects.first {
                let cx = main.midX, cy = main.midY
                if abs(cx - 0.5) < 0.08 && abs(cy - 0.5) < 0.1 {
                    tips.append(CompositionTip(icon: "checkmark", text: "物品居中，主体突出", good: true))
                    score += 6
                } else {
                    tips.append(CompositionTip(icon: "scope", text: "物品模式建议主体居中，方便看清全貌", good: false))
                    score -= 5
                }
            }
        }

        score = max(20, min(99, score))
        out.score = score
        out.grade = score >= 85 ? "构图很棒" : score >= 70 ? "不错，还能更好" : score >= 55 ? "及格，再调调角度" : "需要重新构图"
        out.summary = "\(out.grade) · 构图评分 \(score) 分"
        out.tips = tips
        return out
    }
}

// MARK: - 绘制层：准星 + 目标圈 + 三分线 + 骨架（白/绿/粉三色，对齐炅图）
final class CompositionOverlayView: UIView {
    var aiOn = true
    var showGrid = true
    var showGolden = false                 // 黄金分割引导线（炅图 goldenGuides）
    var showLevelRing = false              // 陀螺仪水平环（炅图 GyroRing）
    var levelAngle: CGFloat = 0            // 设备横滚角（度）
    var horizonY: CGFloat? = nil           // 风景模式地平线参考
    var result = GuideResult()

    private let amber = UIColor(red: 1.0, green: 0.85, blue: 0.27, alpha: 1) // 原生相机对焦黄
    private let greenC = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

    override init(frame: CGRect) { super.init(frame: frame); commonInit() }
    required init?(coder: NSCoder) { super.init(coder: coder); commonInit() }
    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    private func viewPoint(_ n: CGPoint) -> CGPoint {
        CGPoint(x: min(max(n.x, 0), 1) * bounds.width,
                y: min(max(n.y, 0), 1) * bounds.height)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.clear(bounds)
        let r = bounds
        guard r.width > 1, r.height > 1 else { return }
        guard aiOn else { return }

        // 三分线（开关控制，默认开）
        if showGrid { drawGrid(ctx, r) }

        // 黄金分割引导线（炅图 goldenGuides，开关控制）
        if showGolden { drawGolden(ctx, r) }

        // 风景地平线参考线（Vision 检测出的水平线）
        if let hy = horizonY { drawHorizon(ctx, r, hy) }

        // ① 固定推荐构图框——明确告诉用户"人/物应该站这里"
        if result.targetBox != .zero {
            let tb = normalizedRect(result.targetBox, in: r)
            drawTargetBox(ctx, tb, ready: result.ready, label: result.title)
        }

        // ② 平滑后的主体框（检测到的实际位置，不再用飘动黄点）
        if result.hasSubject && result.subjectBox != .zero {
            let sb = normalizedRect(result.subjectBox, in: r)
            drawSubjectBox(ctx, sb, ready: result.ready)
        }

        // 炅图引导连线：固定脚点 → 平滑主体框（还原 shot4 白虚线，不引入飘动点）
        if result.targetBox != .zero && result.hasSubject && result.subjectBox != .zero {
            let tb = normalizedRect(result.targetBox, in: r)
            let sb = normalizedRect(result.subjectBox, in: r)
            drawGuideLink(ctx, tb, sb, ready: result.ready)
        }

        // 人像骨架
        if !result.poseJoints.isEmpty { drawSkeleton(ctx, result.poseJoints, r) }

        // 中央固定对焦点（小黄点，不动）
        drawReticle(ctx, r)
    }

    private func normalizedRect(_ n: CGRect, in r: CGRect) -> CGRect {
        CGRect(x: r.minX + n.minX * r.width,
               y: r.minY + n.minY * r.height,
               width: n.width * r.width,
               height: n.height * r.height)
    }

    private func drawGrid(_ ctx: CGContext, _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 6])
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3
            let y = r.minY + r.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: r.minY)); ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.strokePath(); ctx.restoreGState()
    }

    /// 黄金分割引导线：0.382 / 0.618 四条线 + 四个交点小圆（炅图 goldenGuides）
    private func drawGolden(_ ctx: CGContext, _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.cyan.withAlphaComponent(0.30).cgColor)
        ctx.setLineWidth(1)
        let g: [CGFloat] = [0.382, 0.618]
        for v in g {
            let x = r.minX + r.width * v
            let y = r.minY + r.height * v
            ctx.move(to: CGPoint(x: x, y: r.minY)); ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.strokePath()
        ctx.setFillColor(UIColor.cyan.withAlphaComponent(0.55).cgColor)
        for gx in g {
            for gy in g {
                let p = CGPoint(x: r.minX + r.width * gx, y: r.minY + r.height * gy)
                ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
            }
        }
        ctx.restoreGState()
    }

    /// 风景地平线参考（绿色横线，提示放三分线）
    private func drawHorizon(_ ctx: CGContext, _ r: CGRect, _ y: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(greenC.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineDash(phase: 0, lengths: [10, 6])
        let yy = r.minY + min(max(y, 0), 1) * r.height
        ctx.move(to: CGPoint(x: r.minX, y: yy)); ctx.addLine(to: CGPoint(x: r.maxX, y: yy))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawSkeleton(_ ctx: CGContext, _ joints: [Int: CGPoint], _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
        ctx.setLineWidth(2); ctx.setLineCap(.round)
        for (a, b) in SKELETON {
            guard let pa = joints[a], let pb = joints[b] else { continue }
            ctx.move(to: viewPoint(pa)); ctx.addLine(to: viewPoint(pb))
        }
        ctx.strokePath()
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.8).cgColor)
        for (_, p) in joints {
            let v = viewPoint(p)
            ctx.fillEllipse(in: CGRect(x: v.x - 2.5, y: v.y - 2.5, width: 5, height: 5))
        }
        ctx.restoreGState()
    }

    /// 中央小黄点（替代原准星圆圈，对齐用户要求）+ 可选陀螺仪水平环
    private func drawReticle(_ ctx: CGContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        ctx.saveGState()
        if showLevelRing {
            // 水平环：外圈 + 随横滚角旋转的水平刻度线，水平时变绿
            let radius: CGFloat = 46
            let leveled = abs(levelAngle) <= 3
            ctx.setStrokeColor((leveled ? greenC : amber).withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(2)
            ctx.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            ctx.strokePath()
            // 倾斜指示线（转到水平即对齐）
            let rad = levelAngle * CGFloat.pi / 180
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: -rad)
            ctx.setStrokeColor((leveled ? greenC : amber).cgColor)
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: -radius + 4, y: 0)); ctx.addLine(to: CGPoint(x: radius - 4, y: 0))
            ctx.strokePath()
            // 中央固定基准刻度（不动）
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: 0, y: -8)); ctx.addLine(to: CGPoint(x: 0, y: 8))
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.setFillColor(amber.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
        ctx.restoreGState()
    }

    /// 固定推荐构图框：虚线 + 四角 + 顶部文字标签，明确"主体放这里"
    private func drawTargetBox(_ ctx: CGContext, _ box: CGRect, ready: Bool, label: String) {
        ctx.saveGState()
        let col = ready ? greenC : amber
        ctx.setStrokeColor(col.cgColor)
        ctx.setLineWidth(ready ? 3.0 : 2.0)

        // 虚线矩形
        let path = UIBezierPath(roundedRect: box, cornerRadius: 12)
        let dashed: [CGFloat] = ready ? [] : [8, 6]
        path.setLineDash(dashed, count: dashed.count, phase: 0)
        ctx.addPath(path.cgPath); ctx.strokePath()

        // 四角加重（对焦框角标）
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(3.5)
        let k: CGFloat = min(22, box.width * 0.28)
        let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1),
            (box.minX, box.maxY, 1, -1), (box.maxX, box.maxY, -1, -1)
        ]
        for (x, y, sx, sy) in corners {
            ctx.move(to: CGPoint(x: x + sx * k, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y + sy * k))
        }
        ctx.strokePath()

        // 顶部文字标签
        if !label.isEmpty {
            let text = label as NSString
            let font = UIFont.systemFont(ofSize: 13, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.black
            ]
            let tw = text.size(withAttributes: attrs).width
            let tagW: CGFloat = tw + 20
            let tagH: CGFloat = 22
            let tagX = box.midX - tagW / 2
            let tagY = box.minY - tagH - 6
            ctx.setFillColor(col.cgColor)
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: tagX, y: tagY, width: tagW, height: tagH), cornerRadius: 11).cgPath)
            ctx.fillPath()
            text.draw(at: CGPoint(x: tagX + 10, y: tagY + 3), withAttributes: attrs)
        }

        // 到位打勾
        if ready {
            let cx = box.maxX - 6, cy = box.minY + 6
            ctx.setLineWidth(3); ctx.setStrokeColor(UIColor.white.cgColor); ctx.setLineCap(.round)
            let q = UIBezierPath()
            q.move(to: CGPoint(x: cx - 20, y: cy))
            q.addLine(to: CGPoint(x: cx - 13, y: cy + 7))
            q.addLine(to: CGPoint(x: cx + 2, y: cy - 9))
            ctx.addPath(q.cgPath); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 检测到的主体框（平滑后）：白色实线，到位变绿
    private func drawSubjectBox(_ ctx: CGContext, _ box: CGRect, ready: Bool) {
        ctx.saveGState()
        ctx.setStrokeColor((ready ? greenC : UIColor.white.withAlphaComponent(0.85)).cgColor)
        ctx.setLineWidth(2)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 8).cgPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 炅图 shot4：推荐框底部脚点 → 主体框下缘对准点，白虚线连线
    private func drawGuideLink(_ ctx: CGContext, _ tb: CGRect, _ sb: CGRect, ready: Bool) {
        ctx.saveGState()
        let foot = CGPoint(x: tb.midX, y: tb.maxY - 10)         // 推荐站位脚点（固定）
        let aim = CGPoint(x: sb.midX, y: sb.maxY - 10)          // 主体当前脚点（已强平滑）
        let col = ready ? greenC : UIColor.white.withAlphaComponent(0.75)
        ctx.setStrokeColor(col.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [5, 5])
        ctx.move(to: foot); ctx.addLine(to: aim)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        // 脚点（空心圆 + 十字，炅图站位标记）
        ctx.setStrokeColor((ready ? greenC : amber).cgColor)
        ctx.setLineWidth(2)
        ctx.addEllipse(in: CGRect(x: foot.x - 8, y: foot.y - 8, width: 16, height: 16))
        ctx.strokePath()
        // 主体对准点（实心小圆）
        ctx.setFillColor(col.cgColor)
        ctx.fillEllipse(in: CGRect(x: aim.x - 4, y: aim.y - 4, width: 8, height: 8))
        ctx.restoreGState()
    }
}

// MARK: - 【炅图能力移植】胶片滤镜 / AI修图 / 水印 / 姿势库 / 专业编辑页（端上离线版）

/// 胶片滤镜参数（对应炅图 27 组 3D LUT 的端上轻量实现）
struct FilterParams {
    var saturation: CGFloat = 1
    var contrast: CGFloat = 1
    var brightness: CGFloat = 0
    var vibrance: CGFloat = 0
    var temperature: CGFloat = 0
    var sepia: CGFloat = 0
    var mono: CGFloat = 0
    var gamma: CGFloat = 1
    var exposure: CGFloat = 0
    var highlight: CGFloat = 1
    var shadow: CGFloat = 0
    var sharpen: CGFloat = 0
}

/// 胶片滤镜预设组
enum FilmFilter: Int, CaseIterable, Identifiable {
    case original = 0, clean, warm, film, retro, mono, cool, japan, sunset, vivid
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .original: return "原图"
        case .clean: return "清透"
        case .warm: return "暖阳"
        case .film: return "胶片"
        case .retro: return "复古"
        case .mono: return "黑白"
        case .cool: return "冷调"
        case .japan: return "日系"
        case .sunset: return "黄昏"
        case .vivid: return "鲜艳"
        }
    }
    var params: FilterParams {
        switch self {
        case .original: return FilterParams()
        case .clean:  return FilterParams(saturation: 1.05, contrast: 1.06, brightness: 0.01, vibrance: 0.15, sharpen: 0.25)
        case .warm:   return FilterParams(saturation: 1.08, contrast: 1.04, vibrance: 0.20, temperature: 0.60, shadow: 0.10)
        case .film:   return FilterParams(saturation: 0.88, contrast: 1.12, vibrance: 0.12, temperature: 0.35, sepia: 0.12, gamma: 0.92, shadow: 0.18)
        case .retro:  return FilterParams(saturation: 0.82, contrast: 1.05, temperature: 0.30, sepia: 0.28, gamma: 1.06, shadow: 0.22)
        case .mono:   return FilterParams(saturation: 0, contrast: 1.18, mono: 1, sharpen: 0.30)
        case .cool:   return FilterParams(saturation: 0.95, contrast: 1.08, vibrance: 0.10, temperature: -0.70, shadow: 0.08)
        case .japan:  return FilterParams(saturation: 0.90, contrast: 0.92, brightness: 0.03, vibrance: 0.10, temperature: 0.20, highlight: 0.85, shadow: 0.35)
        case .sunset: return FilterParams(saturation: 1.12, contrast: 1.06, vibrance: 0.25, temperature: 0.85, sepia: 0.15)
        case .vivid:  return FilterParams(saturation: 1.30, contrast: 1.12, vibrance: 0.45, sharpen: 0.30)
        }
    }
    func apply(to image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let p = params
        var ci = CIImage(cgImage: cg)
        let ctx = CIContext(options: nil)
        func chain(_ name: String, _ kv: [String: Any]) { ci = ci.applyingFilter(name, parameters: kv) }
        if p.saturation != 1 || p.contrast != 1 || p.brightness != 0 {
            chain("CIColorControls", [kCIInputSaturationKey: p.saturation, kCIInputContrastKey: p.contrast, kCIInputBrightnessKey: p.brightness])
        }
        if p.vibrance != 0 { chain("CIVibrance", ["inputAmount": p.vibrance]) }
        if p.temperature != 0 {
            let target = 6500 - p.temperature * 1800
            chain("CITemperatureAndTint", ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: target, y: 0)])
        }
        if p.sepia != 0 { chain("CISepiaTone", ["inputIntensity": p.sepia]) }
        if p.mono > 0 { chain("CIColorMonochrome", ["inputIntensity": p.mono, kCIInputColorKey: CIColor.white]) }
        if p.gamma != 1 { chain("CIGammaAdjust", ["inputPower": p.gamma]) }
        if p.exposure != 0 { chain("CIExposureAdjust", [kCIInputEVKey: p.exposure]) }
        if p.highlight != 1 || p.shadow != 0 {
            chain("CIHighlightShadowAdjust", ["inputHighlightAmount": p.highlight, "inputShadowAmount": p.shadow])
        }
        if p.sharpen > 0 { chain("CISharpenLuminance", ["inputSharpness": p.sharpen, kCIInputRadiusKey: 1.5]) }
        guard let out = ctx.createCGImage(ci, from: ci.extent) else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// AI 一键修图方案（对应炅图 RetouchAnalyzer → RetouchPlan → RetouchRenderer）
struct RetouchPlan {
    var exposure: CGFloat = 0
    var contrast: CGFloat = 1
    var saturation: CGFloat = 1
    var vibrance: CGFloat = 0
    var shadow: CGFloat = 0
    var highlight: CGFloat = 1
    var sharpen: CGFloat = 0
    var warmth: CGFloat = 0
    var note: String = ""
}

final class AIRetouch {
    static let shared = AIRetouch()
    private let ctx = CIContext(options: nil)

    /// 采样整图平均亮度（0~1），用于自动判断明暗
    private func averageLuma(_ image: UIImage) -> CGFloat {
        guard let cg = image.cgImage else { return 0.5 }
        guard let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.5 }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = c.data else { return 0.5 }
        let p = data.assumingMemoryBound(to: UInt8.self)
        let r = CGFloat(p[0]) / 255, g = CGFloat(p[1]) / 255, b = CGFloat(p[2]) / 255
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    func analyze(_ image: UIImage, mode: SceneMode) -> RetouchPlan {
        var plan = RetouchPlan()
        let luma = averageLuma(image)
        if luma < 0.35 {
            plan.exposure = 0.45; plan.shadow = 0.55; plan.contrast = 1.08
            plan.note = "AI 识别为暗光片，已提亮阴影"
        } else if luma > 0.72 {
            plan.exposure = -0.25; plan.highlight = 0.80; plan.contrast = 1.06
            plan.note = "AI 识别为高亮片，已压制高光"
        } else {
            plan.exposure = 0.12; plan.shadow = 0.18; plan.contrast = 1.06
            plan.note = "AI 自动平衡明暗"
        }
        plan.saturation = 1.08
        plan.vibrance = 0.22
        plan.sharpen = 0.35
        if mode == .portrait { plan.warmth = 0.25; plan.note += " · 人像肤色微调暖" }
        return plan
    }

    func render(_ image: UIImage, plan: RetouchPlan) -> UIImage {
        guard let cg = image.cgImage else { return image }
        var ci = CIImage(cgImage: cg)
        func chain(_ name: String, _ kv: [String: Any]) { ci = ci.applyingFilter(name, parameters: kv) }
        chain("CIHighlightShadowAdjust", ["inputHighlightAmount": plan.highlight, "inputShadowAmount": plan.shadow])
        chain("CIColorControls", [kCIInputSaturationKey: plan.saturation, kCIInputContrastKey: plan.contrast])
        if plan.vibrance != 0 { chain("CIVibrance", ["inputAmount": plan.vibrance]) }
        if plan.warmth != 0 {
            let target = 6500 - plan.warmth * 1500
            chain("CITemperatureAndTint", ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: target, y: 0)])
        }
        if plan.exposure != 0 { chain("CIExposureAdjust", [kCIInputEVKey: plan.exposure]) }
        if plan.sharpen > 0 { chain("CISharpenLuminance", ["inputSharpness": plan.sharpen, kCIInputRadiusKey: 1.6]) }
        guard let out = ctx.createCGImage(ci, from: ci.extent) else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// 水印元数据
struct WatermarkMeta {
    var date = ""
    var device = ""
    var mode = ""
    var score = ""
    var filter = ""
    var exposure = ""
}

/// 水印三模板（对应炅图 WatermarkTemplate/Layout/Field）
enum WatermarkTemplate: Int, CaseIterable, Identifiable {
    case off = 0, classic, params, minimal
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .off: return "无"
        case .classic: return "经典白框"
        case .params: return "参数党"
        case .minimal: return "极简"
        }
    }
}

func renderWatermark(_ image: UIImage, template: WatermarkTemplate, meta: WatermarkMeta) -> UIImage {
    if template == .off { return image }
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = image.scale
    return UIGraphicsImageRenderer(size: image.size, format: fmt).image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let w = image.size.width, h = image.size.height
        let pad = max(12, w * 0.035)
        let font = max(13, w * 0.03)
        switch template {
        case .off: break
        case .classic:
            let barH = font * 2.8
            UIColor.black.withAlphaComponent(0.40).setFill()
            UIRectFill(CGRect(x: 0, y: h - barH, width: w, height: barH))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: font, weight: .medium), .foregroundColor: UIColor.white]
            (meta.date as NSString).draw(at: CGPoint(x: pad, y: h - barH + font * 0.35), withAttributes: attrs)
            ("\(meta.device) · 构图教练" as NSString).draw(at: CGPoint(x: pad, y: h - barH + font * 1.5), withAttributes: attrs)
        case .params:
            let lines = [
                "\(meta.date)  \(meta.device)",
                "模式 \(meta.mode)   构图 \(meta.score)分",
                "滤镜 \(meta.filter)   曝光 \(meta.exposure)"
            ]
            let barH = font * CGFloat(lines.count + 1)
            UIColor.black.withAlphaComponent(0.50).setFill()
            UIRectFill(CGRect(x: 0, y: h - barH, width: w, height: barH))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: font * 0.86, weight: .medium), .foregroundColor: UIColor.white]
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: pad, y: h - barH + pad * 0.5 + CGFloat(i) * font), withAttributes: attrs)
            }
        case .minimal:
            let s = "\(meta.date) · 构图教练"
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: font * 0.8, weight: .regular), .foregroundColor: UIColor.white.withAlphaComponent(0.9)]
            let tw = (s as NSString).size(withAttributes: attrs).width
            (s as NSString).draw(at: CGPoint(x: w - pad - tw, y: h - pad - font), withAttributes: attrs)
        }
    }
}

/// 姿势参考卡（对应炅图 PoseLibrary / PhotographerReveal，端上文案版）
struct PoseItem: Identifiable {
    let id = UUID()
    let category: String      // 人像 / 风景 / 物品
    let sizeTag: String       // 全身 / 七分 / 半身 / 特写（对应炅图标签筛选）
    let title: String
    let icon: String
    let photo: String         // 打包进 App bundle 的真人示例图名
    let points: [String]
}

let POSE_LIBRARY: [PoseItem] = [
    // 人像：对应炅图「推荐姿势」shot2 的真人姿势网格
    PoseItem(category: "人像", sizeTag: "七分", title: "回头双比耶", icon: "person.fill", photo: "pose_1",
             points: ["身体侧对镜头，回头看镜头笑", "双手在脸侧比耶，肘部放松", "重心放一条腿，另一条腿前伸", "人放在画面黄金分割竖线上"]),
    PoseItem(category: "人像", sizeTag: "半身", title: "回眸望海", icon: "person.crop.circle", photo: "pose_2",
             points: ["侧身站立再缓缓回眸", "肩膀与脸形成轻微角度", "下巴微收，眼神看镜头", "背景选干净、光线柔和处"]),
    PoseItem(category: "人像", sizeTag: "全身", title: "草地坐姿", icon: "figure.walk", photo: "pose_3",
             points: ["坐在画面下三分之一处", "一条腿伸直、一条腿屈起", "手自然搭在腿或支撑物上", "镜头略高于视线，留天留白"]),
    PoseItem(category: "人像", sizeTag: "半身", title: "捧杯仰望", icon: "cup.and.saucer.fill", photo: "pose_4",
             points: ["双手捧杯靠近下巴", "视线微微上扬看远处", "侧脸轮廓清晰、补光在脸部", "背景虚化突出人物"]),
    PoseItem(category: "人像", sizeTag: "特写", title: "抱物撩发", icon: "person.crop.circle.fill", photo: "pose_5",
             points: ["抱住玩偶或道具增加亲和感", "一只手轻撩耳侧头发", "眼神直视镜头，表情放松", "半身构图，头顶留呼吸空间"]),
    PoseItem(category: "人像", sizeTag: "半身", title: "举起美食", icon: "fork.knife", photo: "pose_6",
             points: ["把食物举到脸侧齐平位置", "身体微前倾，笑容自然", "食物与脸都清晰对焦", "俯角 15° 更有食欲感"]),
    // 风景：对应炅图「风景摄影师 Vista」示例
    PoseItem(category: "风景", sizeTag: "全身", title: "云海三分", icon: "cloud.sun.fill", photo: "show_vista_1",
             points: ["地平线放在下三分之一更有天空", "打开水平环把手机摆平", "用山脊做引导线", "等光线柔和的时段"]),
    PoseItem(category: "风景", sizeTag: "全身", title: "引导线构图", icon: "arrow.left.and.right", photo: "show_vista_2",
             points: ["用溪流、道路做引导线", "引导线指向主体或消失点", "主体放三分点", "压低机位增强纵深"]),
    PoseItem(category: "风景", sizeTag: "全身", title: "星空对称", icon: "sparkles", photo: "show_vista_3",
             points: ["山脊居中做对称构图", "地平线摆平，找前景呼应", "长曝光收更多星光", "关闭闪光灯与补光"]),
    // 物品
    PoseItem(category: "物品", sizeTag: "特写", title: "居中特写", icon: "scope", photo: "pose_6",
             points: ["主体放画面正中", "靠近让主体占画面 40%~60%", "背景干净、避免杂物", "从主体高度平拍"]),
    PoseItem(category: "物品", sizeTag: "特写", title: "俯拍平铺", icon: "sun.max.fill", photo: "pose_4",
             points: ["手机正对下方俯拍", "物品摆成网格或对称", "保持光线均匀无阴影", "留出四周留白"]),
]

struct PoseLibraryView: View {
    var onClose: () -> Void
    @State private var tab = 0
    private let cats = ["人像", "风景", "物品"]
    private let accent = Color(red: 1.0, green: 0.78, blue: 0.34)
    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.08).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button(action: onClose) { HStack { Image(systemName: "chevron.left"); Text("返回") } }
                    Spacer()
                    Text("姿势参考").font(.headline).foregroundColor(.white)
                    Spacer()
                    Text(" ").frame(width: 52)
                }.foregroundColor(accent).padding()
                Picker("", selection: $tab) {
                    ForEach(0..<cats.count, id: \.self) { i in Text(cats[i]).tag(i) }
                }.pickerStyle(.segmented).padding(.horizontal)
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(POSE_LIBRARY.filter { $0.category == cats[tab] }) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: item.icon).foregroundColor(accent)
                                    Text(item.title).font(.headline).foregroundColor(.white)
                                }
                                ForEach(item.points, id: \.self) { pt in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("•").foregroundColor(accent)
                                        Text(pt).font(.footnote).foregroundColor(.white.opacity(0.86))
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                            .padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.07)).cornerRadius(12)
                        }
                    }.padding()
                }
            }
        }
    }
}

/// 指定圆角扩展（底部弹窗用顶部圆角）
extension View {
    func cornerRadius(_ radius: CGFloat, corners: UIRectCorner) -> some View {
        clipShape(RoundedCornerShape(radius: radius, corners: corners))
    }
}
struct RoundedCornerShape: Shape {
    var radius: CGFloat
    var corners: UIRectCorner
    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(roundedRect: rect, byRoundingCorners: corners,
                                cornerRadii: CGSize(width: radius, height: radius))
        return Path(path.cgPath)
    }
}

/// 炅图样式：底部弹出的「推荐姿势」卡片（标签筛选 + 姿势网格）
struct PoseSheetView: View {
    let mode: SceneMode
    var onClose: () -> Void
    var onPick: ((PoseItem) -> Void)? = nil
    @State private var tab = 0
    @State private var picked: PoseItem?
    private let cats = ["全部", "全身", "七分", "半身", "特写"]
    private let accent = Color(red: 1.0, green: 0.78, blue: 0.34)
    private var category: String {
        mode == .scene ? "风景" : (mode == .object ? "物品" : "人像")
    }
    private var baseItems: [PoseItem] {
        let base = POSE_LIBRARY.filter { $0.category == category }
        return base.isEmpty ? POSE_LIBRARY.filter { $0.category == "人像" } : base
    }
    private var items: [PoseItem] {
        tab == 0 ? baseItems : baseItems.filter { $0.sizeTag == cats[tab] }
    }
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                // 拖拽条 + 标题
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 36, height: 4)
                HStack {
                    Text("推荐姿势").font(.headline).foregroundColor(.white)
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").foregroundColor(.white.opacity(0.7)) }
                }
                Text("识别到「\(mode == .scene ? "室外" : "室内")」，适合的姿势排在前面")
                    .font(.caption).foregroundColor(.white.opacity(0.6)).frame(maxWidth: .infinity, alignment: .leading)

                // 标签筛选（真生效）
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(0..<cats.count, id: \.self) { i in
                            Button(action: { tab = i }) {
                                Text(cats[i]).font(.caption).padding(.horizontal, 14).padding(.vertical, 6)
                                    .background(tab == i ? accent : Color.white.opacity(0.12))
                                    .foregroundColor(tab == i ? .black : .white).cornerRadius(15)
                            }
                        }
                    }
                }

                // 姿势网格（3 列，炅图 shot2 样式 + 真人示例图）
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                ZStack(alignment: .topLeading) {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1))
                                        .frame(height: 118)
                                        .overlay(
                                            BundledPhoto(name: item.photo).scaledToFill()
                                                .frame(height: 118).clipped().cornerRadius(8)
                                        )
                                    Text("适合").font(.caption2).bold().padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(accent).foregroundColor(.black).cornerRadius(6).padding(4)
                                }
                                Text(item.title).font(.caption).foregroundColor(.white).lineLimit(1)
                                Text("\(item.sizeTag) · \(category == "人像" ? "站姿" : "构图")")
                                    .font(.caption2).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                            }
                            .onTapGesture { picked = item }
                        }
                    }
                }.frame(height: 270)

                if let p = picked {
                    // 选中姿势：左侧大图示例 + 右侧摆拍要点（炅图摄影师范例引导）
                    HStack(alignment: .top, spacing: 10) {
                        BundledPhoto(name: p.photo).scaledToFill()
                            .frame(width: 92, height: 122).clipped().cornerRadius(8)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.title).font(.subheadline).bold().foregroundColor(accent)
                            ForEach(p.points, id: \.self) { pt in
                                HStack(alignment: .top, spacing: 5) {
                                    Text("•").foregroundColor(accent)
                                    Text(pt).font(.caption2).foregroundColor(.white.opacity(0.85))
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(Color.white.opacity(0.07)).cornerRadius(10)

                    Button(action: {
                        onPick?(p)
                        onClose()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.square").foregroundColor(.black)
                            Text("照着这个姿势摆").font(.subheadline).bold().foregroundColor(.black)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(accent).cornerRadius(22)
                    }
                }

                HStack(spacing: 12) {
                    Button(action: onClose) {
                        Text(picked == nil ? "跳过，直接构图" : "不用参考图，直接构图")
                            .font(.subheadline).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(Color.white.opacity(0.12)).cornerRadius(22)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 16)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12))
            .cornerRadius(22, corners: [.topLeft, .topRight])
        }
    }
}

/// 炅图样式：底部弹出的「智能滤镜推荐」面板（横向缩略图 + 强度滑杆 + 对比）
struct FilterPanelView: View {
    var onClose: () -> Void
    @State private var selected = 0
    @State private var intensity: Double = 0.85
    private let accent = Color(red: 1.0, green: 0.78, blue: 0.34)
    private let filters = FilmFilter.allCases
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 36, height: 4)
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").foregroundColor(accent)
                        Text("智能推荐").font(.headline).foregroundColor(.white)
                    }
                    Text("日常 · 色彩偏淡 → 清透").font(.caption).foregroundColor(.white.opacity(0.6))
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").foregroundColor(.white.opacity(0.7)) }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(0..<filters.count, id: \.self) { i in
                            VStack(spacing: 6) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10).fill(filterTint(i))
                                        .frame(width: 68, height: 68)
                                    if selected == i {
                                        RoundedRectangle(cornerRadius: 10).stroke(accent, lineWidth: 2.5).frame(width: 68, height: 68)
                                    }
                                }
                                Text(filters[i].label).font(.caption2)
                                    .foregroundColor(selected == i ? accent : .white.opacity(0.75))
                            }.onTapGesture { selected = i }
                        }
                    }
                }

                HStack {
                    Text("强度").font(.caption).foregroundColor(.white.opacity(0.7))
                    Slider(value: $intensity, in: 0...1).accentColor(accent)
                    Text("\(Int(intensity * 100))").font(.caption).foregroundColor(accent).frame(width: 30)
                }

                HStack(spacing: 12) {
                    Button(action: onClose) {
                        HStack(spacing: 6) { Image(systemName: "xmark"); Text("关闭推荐") }
                            .font(.subheadline).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(Color.white.opacity(0.12)).cornerRadius(22)
                    }
                    Button(action: onClose) {
                        HStack(spacing: 6) { Image(systemName: "arrow.left.and.right"); Text("对比") }
                            .font(.subheadline).foregroundColor(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(accent).cornerRadius(22)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 16)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12))
            .cornerRadius(22, corners: [.topLeft, .topRight])
        }
    }
    private func filterTint(_ i: Int) -> Color {
        let palette: [Color] = [.gray, .cyan.opacity(0.6), .orange.opacity(0.7), .yellow.opacity(0.5),
                                .purple.opacity(0.6), .green.opacity(0.5), .pink.opacity(0.6), .blue.opacity(0.6),
                                .orange, .red.opacity(0.6)]
        return palette[i % palette.count]
    }
}

/// 专业编辑页：胶片滤镜 + AI修图 + 水印三模板 + 社媒尺寸（全部实时预览）
struct ProEditView: View {
    let source: UIImage
    let mode: SceneMode
    var onSave: (UIImage) -> Void
    var onCancel: () -> Void
    @State private var filter: FilmFilter = .original
    @State private var retouchOn = false
    @State private var template: WatermarkTemplate = .params
    @State private var ratio: OutputRatio = .original
    @State private var preview: UIImage = UIImage()
    @State private var planNote = ""
    @State private var busy = true
    private let accent = Color(red: 1.0, green: 0.78, blue: 0.34)

    private var modeText: String {
        switch mode { case .portrait: return "人像"; case .scene: return "风景"; case .object: return "物品" }
    }
    private var meta: WatermarkMeta {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        return WatermarkMeta(date: f.string(from: Date()), device: UIDevice.current.model,
                             mode: modeText, score: "—", filter: filter.label, exposure: retouchOn ? "AI" : "手动")
    }
    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button(action: onCancel) { HStack { Image(systemName: "chevron.left"); Text("返回") } }
                    Spacer()
                    Text("专业编辑").font(.headline).foregroundColor(.white)
                    Spacer()
                    Button(action: { onSave(preview) }) { Text("保存").fontWeight(.semibold) }
                }.foregroundColor(accent).padding()

                ZStack {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 10)
                    if busy { ProgressView().tint(.yellow) }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("胶片滤镜").font(.caption).foregroundColor(.gray)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(FilmFilter.allCases, id: \.rawValue) { flt in
                                        Button(action: { filter = flt }) { Text(flt.label).font(.caption) }
                                            .foregroundColor(filter == flt ? .black : .white)
                                            .padding(.horizontal, 12).padding(.vertical, 7)
                                            .background(filter == flt ? accent : Color.white.opacity(0.14)).cornerRadius(15)
                                    }
                                }
                            }
                        }
                        Button(action: {
                            retouchOn.toggle()
                            if retouchOn { planNote = AIRetouch.shared.analyze(source, mode: mode).note }
                        }) {
                            HStack {
                                Image(systemName: retouchOn ? "checkmark.circle.fill" : "sparkles")
                                Text("AI 一键修图")
                                Spacer()
                                if retouchOn { Text("已开启").font(.caption) }
                            }
                        }.foregroundColor(.white).padding().background(Color.white.opacity(0.1)).cornerRadius(10)
                        if retouchOn && !planNote.isEmpty { Text(planNote).font(.caption2).foregroundColor(accent) }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("水印模板").font(.caption).foregroundColor(.gray)
                            HStack(spacing: 8) {
                                ForEach(WatermarkTemplate.allCases, id: \.rawValue) { t in
                                    Button(action: { template = t }) { Text(t.label).font(.caption) }
                                        .foregroundColor(template == t ? .black : .white).padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(template == t ? accent : Color.white.opacity(0.14)).cornerRadius(14)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("社媒尺寸").font(.caption).foregroundColor(.gray)
                            HStack(spacing: 8) {
                                ForEach(OutputRatio.allCases, id: \.rawValue) { r in
                                    Button(action: { ratio = r }) { Text(r.label).font(.caption) }
                                        .foregroundColor(ratio == r ? .black : .white).padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(ratio == r ? accent : Color.white.opacity(0.14)).cornerRadius(14)
                                }
                            }
                        }
                    }.padding(.horizontal)
                }.frame(maxHeight: 250)
            }
        }
        .onAppear { rebuild() }
        .onChange(of: filter) { _ in rebuild() }
        .onChange(of: retouchOn) { _ in rebuild() }
        .onChange(of: template) { _ in rebuild() }
        .onChange(of: ratio) { _ in rebuild() }
    }
    private func rebuild() {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var img = filter.apply(to: source)
            if retouchOn { img = AIRetouch.shared.render(img, plan: AIRetouch.shared.analyze(source, mode: mode)) }
            img = renderOutput(img, ratio: ratio, watermark: false)
            img = renderWatermark(img, template: template, meta: meta)
            DispatchQueue.main.async { self.preview = img; self.busy = false }
        }
    }
}

// MARK: - 出片编辑页（比例 + 参数水印，保留）
enum OutputRatio: Int, CaseIterable {
    case original = 0, r3x4 = 1, r1x1 = 2, r9x16 = 3, r4x5 = 4, r16x9 = 5
    var label: String {
        switch self {
        case .original: return "原图"
        case .r3x4: return "3:4"
        case .r1x1: return "1:1"
        case .r9x16: return "9:16"
        case .r4x5: return "4:5"
        case .r16x9: return "16:9"
        }
    }
    var value: CGFloat? {
        switch self {
        case .original: return nil
        case .r3x4: return 3.0/4.0
        case .r1x1: return 1.0
        case .r9x16: return 9.0/16.0
        case .r4x5: return 4.0/5.0
        case .r16x9: return 16.0/9.0
        }
    }
}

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
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = img.scale
    return UIGraphicsImageRenderer(size: img.size, format: fmt).image { _ in
        img.draw(in: CGRect(origin: .zero, size: img.size))
        let w = img.size.width, h = img.size.height
        let pad: CGFloat = max(12, w * 0.03)
        let fontSize: CGFloat = max(13, w * 0.032)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let lines = [f.string(from: Date()), "\(UIDevice.current.model) · 构图教练"]
        UIColor.black.withAlphaComponent(0.35).setFill()
        let boxH = fontSize * CGFloat(lines.count + 1)
        UIRectFill(CGRect(x: 0, y: h - boxH, width: w, height: boxH))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium), .foregroundColor: UIColor.white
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
    private var preview: UIImage { renderOutput(source, ratio: ratio, watermark: watermark) }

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
                }.padding()
                Image(uiImage: preview).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal)
                HStack(spacing: 10) {
                    ForEach(OutputRatio.allCases, id: \.rawValue) { r in
                        Button(r.label) { ratio = r }
                            .foregroundColor(ratio == r ? .black : .white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(ratio == r ? Color(red: 1.0, green: 0.78, blue: 0.34) : Color.white.opacity(0.15))
                            .cornerRadius(16)
                    }
                }.padding(.top, 12)
                Toggle("参数水印", isOn: $watermark).foregroundColor(.white).padding()
            }
        }
    }
}

// MARK: - 把构图建议画到照片上（三分线 / 主体框 / 脸框 / 准星 / 水平线）
private func renderAnnotated(_ image: UIImage, analysis: PhotoAnalysis) -> UIImage {
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = image.scale
    return UIGraphicsImageRenderer(size: image.size, format: fmt).image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let r = CGRect(origin: .zero, size: image.size)
        let w = r.width, h = r.height
        let yellow = UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1)
        let green = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
        let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

        // 三分线
        UIColor.white.withAlphaComponent(0.42).setStroke()
        let grid = UIBezierPath()
        grid.lineWidth = max(1, w * 0.003)
        let dash: [CGFloat] = [max(3, w * 0.012), max(5, w * 0.018)]
        grid.setLineDash(dash, count: 2, phase: 0)
        for i in 1...2 {
            let x = w * CGFloat(i) / 3, y = h * CGFloat(i) / 3
            grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: h))
            grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: w, y: y))
        }
        grid.stroke()

        // 主体框（主框黄色较粗，其余淡黄）
        for (i, b) in analysis.subjectBoxes.enumerated() {
            (i == 0 ? yellow : yellow.withAlphaComponent(0.55)).setStroke()
            let p = UIBezierPath(rect: CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h))
            p.lineWidth = max(2, w * (i == 0 ? 0.007 : 0.004))
            p.stroke()
        }
        // 人脸框（粉色）
        for b in analysis.faceBoxes {
            pink.setStroke()
            let p = UIBezierPath(rect: CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h))
            p.lineWidth = max(2, w * 0.005)
            p.stroke()
        }
        // 风景水平线参考
        if let hy = analysis.horizonY {
            green.withAlphaComponent(0.85).setStroke()
            let y = hy * h
            let p = UIBezierPath()
            p.lineWidth = max(2, w * 0.005)
            let hdash: [CGFloat] = [max(6, w * 0.02), max(4, w * 0.012)]
            p.setLineDash(hdash, count: 2, phase: 0)
            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
            p.stroke()
        }
        // 中央准星
        UIColor.white.withAlphaComponent(0.9).setStroke()
        let c = CGPoint(x: w / 2, y: h / 2)
        let k = max(10, w * 0.03)
        let reticle = UIBezierPath()
        reticle.lineWidth = max(2, w * 0.004)
        reticle.move(to: CGPoint(x: c.x - k, y: c.y)); reticle.addLine(to: CGPoint(x: c.x - k * 0.35, y: c.y))
        reticle.move(to: CGPoint(x: c.x + k * 0.35, y: c.y)); reticle.addLine(to: CGPoint(x: c.x + k, y: c.y))
        reticle.move(to: CGPoint(x: c.x, y: c.y - k)); reticle.addLine(to: CGPoint(x: c.x, y: c.y - k * 0.35))
        reticle.move(to: CGPoint(x: c.x, y: c.y + k * 0.35)); reticle.addLine(to: CGPoint(x: c.x, y: c.y + k))
        reticle.stroke()
    }
}

// MARK: - 分析结果页：评分 + 角度/位置建议 + 标注图，可重拍或去出片
struct AnalysisView: View {
    let image: UIImage
    let analysis: PhotoAnalysis
    var onRetake: () -> Void
    var onSave: () -> Void
    var onEdit: (() -> Void)? = nil
    @State private var showOriginal = false

    private var displayed: UIImage { showOriginal ? image : renderAnnotated(image, analysis: analysis) }
    private let pink = Color(red: 1.0, green: 0.42, blue: 0.62)

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea()
            VStack(spacing: 0) {
                // 顶栏
                HStack {
                    Button(action: onRetake) {
                        HStack(spacing: 4) { Image(systemName: "chevron.left"); Text("重拍") }
                    }
                    Spacer()
                    Text("构图分析").font(.headline).foregroundColor(.white)
                    Spacer()
                    Button(action: { showOriginal.toggle() }) {
                        Text(showOriginal ? "看标注" : "看原图").font(.subheadline)
                    }
                }
                .foregroundColor(pink)
                .padding(.horizontal, 16).padding(.vertical, 12)

                // 标注图
                Image(uiImage: displayed)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 12)

                // 评分割
                HStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(pink, lineWidth: 4).frame(width: 54, height: 54)
                        Text("\(analysis.score)").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(analysis.summary).font(.subheadline).fontWeight(.semibold).foregroundColor(.white)
                        Text(modeName).font(.caption).foregroundColor(.gray)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.top, 12)

                // 建议列表
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(analysis.tips.enumerated()), id: \.offset) { _, tip in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: tip.icon)
                                    .foregroundColor(tip.good ? Color(red: 0.29, green: 0.88, blue: 0.54) : pink)
                                    .frame(width: 22)
                                Text(tip.text).font(.footnote).foregroundColor(.white.opacity(0.9))
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(12)
                }
                .frame(maxHeight: 190)
                .padding(.horizontal, 14).padding(.top, 8)

                // 底部动作
                if let onEdit = onEdit {
                    Button(action: onEdit) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("滤镜 · AI修图 · 水印 · 姿势").fontWeight(.semibold)
                        }
                        .font(.subheadline).foregroundColor(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color(red: 0.20, green: 0.20, blue: 0.24)).cornerRadius(20)
                    }
                    .padding(.horizontal, 18)
                }
                HStack(spacing: 14) {
                    Button(action: onRetake) {
                        Text("重拍").font(.headline).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Color.white.opacity(0.12)).cornerRadius(24)
                    }
                    Button(action: onSave) {
                        Text("保存照片").font(.headline).foregroundColor(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(pink).cornerRadius(24)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
    }

    private var modeName: String {
        switch analysis.mode {
        case .portrait: return "人像构图诊断"
        case .scene: return "风景构图诊断"
        case .object: return "物品构图诊断"
        }
    }
}

// MARK: - 相机控制器（原生相机界面 + AI 构图内核）
final class CameraViewController: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    // ===== 相机核心（保留）=====
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.h.goutu.session")
    private let videoQueue = DispatchQueue(label: "com.h.goutu.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let movieOutput = AVCaptureMovieFileOutput()   // 视频录制
    private var isRecording = false
    private var recordingURL: URL?
    private var audioInput: AVCaptureDeviceInput?
    private lazy var motionManager = CMMotionManager()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var isCapturing = false
    private var frameCounter = 0
    private var stableTimer: Timer?
    private var countdownTimer: Timer?
    private var countdownLeft = 0
    private var isFront = false
    private var sceneMode: SceneMode = .portrait
    private var aiActive = true
    private var deviceTilt: CGFloat = 0
    private var timerSeconds = 0
    private var filterIndex = 0
    private var rawOn = false
    private var liveOn = false

    // ===== 炅图相机风格 UI =====
    private let previewBox = UIView()          // 全屏取景
    private let overlayView = CompositionOverlayView()
    private let flashView = UIView()

    // 顶部模式胶囊：灵图人像构图 / 风景构图 / 通用构图（可点切换）
    private let modeCapsule = UIView()
    private let modeIcon = UIImageView()
    private let modeTitle = UILabel()
    private let modeSub = UILabel()
    private let modeArrow = UIImageView()
    private var composeMode = 0                // 0人像 1风景 2通用
    var initialComposeMode = 0                 // 引导页选择的初始模式

    // 取景区浮层
    private let flashBtn = UIButton(type: .system)     // 左上闪光灯圆钮
    private let settingsBtn = UIButton(type: .system)  // 右上设置齿轮圆钮
    private let poseBtn = UIButton(type: .system)      // "选姿势"胶囊
    private let guideTextLabel = UILabel()             // 胶囊副标题（底层引用）
    private let aiBadge = UILabel()                    // 保留状态位（底层/校验引用）

    // 姿势参考图浮层（选姿势后半透明叠在取景画面上照着摆）
    private let poseRefView = UIView()
    private let poseRefImg = UIImageView()
    private let poseRefCloseBtn = UIButton(type: .system)
    private var poseRefOn = false

    // 焦距 .5 / 1x / 2 / 3
    private let zoomCapsule = UIView()
    private var zoomButtons: [UIButton] = []
    private var zoomIndex = 1

    // 工具栏行：选择主体 / 调色盘 / 比例 / 翻转
    private let toolRow = UIStackView()
    private let selectSubjectBtn = UIButton(type: .system)
    private let paletteBtn = UIButton(type: .system)
    private let ratioBtn = UIButton(type: .system)
    private let flipBtn = UIButton(type: .system)
    private var ratioIndex = 0                 // 0=3:4 1=1:1 2=9:16 3=原图
    private let ratioLabels = ["3:4", "1:1", "9:16", "原图"]

    // 快门行：滤镜球 / 大白圆快门 / AI构图
    private let filterBallBtn = UIButton(type: .system)
    private let shutterButton = UIButton(type: .custom)
    private let aiComposeBtn = UIButton(type: .system)

    // 底部导航：相册 / 相机
    private let bottomTabs = UIStackView()
    private let albumBtn = UIButton(type: .system)
    private let albumThumb = UIImageView()
    private let cameraTabBtn = UIButton(type: .system)

    // 记录原生模式索引（底层人像虚化判断依赖：4人像 / 1电影效果）
    private var nativeModeIndex = 3

    private let hintLabel = UILabel()
    private var hintWork: DispatchWorkItem?

    private let yellow = UIColor(red: 1.0, green: 0.85, blue: 0.27, alpha: 1)

    // MARK: 生命周期
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        LaunchGuard.shared.installCrashHandler()
        composeMode = initialComposeMode
        setupPreview()
        setupUI()
        observeLife()
        DispatchQueue.main.async { [weak self] in self?.requestCamera() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.startMotion() }
        stableTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            LaunchGuard.shared.markStable()
            self?.checkUpdate()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = previewBox.bounds
        overlayView.frame = previewBox.bounds
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
        // 姿势参考图居中偏上，留出底部工具栏
        let pb = previewBox.bounds
        let refW = min(pb.width * 0.62, 260)
        let refH = refW * 1.33
        poseRefView.frame = CGRect(x: (pb.width - refW) / 2, y: pb.height * 0.16,
                                   width: refW, height: refH)
        poseRefImg.frame = poseRefView.bounds
        poseRefCloseBtn.frame = CGRect(x: poseRefView.frame.midX - 55,
                                       y: poseRefView.frame.maxY + 10, width: 110, height: 28)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isRecording { movieOutput.stopRecording(); isRecording = false }
        stopSession()
        stableTimer?.invalidate()
        countdownTimer?.invalidate()
        if motionManager.isDeviceMotionActive { motionManager.stopDeviceMotionUpdates() }
    }

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewBox.layer.insertSublayer(previewLayer, at: 0)
    }

    // MARK: 炅图相机界面
    private func setupUI() {
        // ===== 全屏取景 =====
        view.addSubview(previewBox)
        previewBox.backgroundColor = UIColor(white: 0.07, alpha: 1)
        previewBox.clipsToBounds = true
        previewBox.addSubview(overlayView)

        // 闪光白层
        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        // ===== 顶部模式胶囊： [图标] 灵图人像构图 / 识别人物，引导距离与姿势  ▾ =====
        view.addSubview(modeCapsule)
        modeCapsule.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        modeCapsule.layer.cornerRadius = 20
        let capTap = UITapGestureRecognizer(target: self, action: #selector(tapModeCapsule))
        modeCapsule.addGestureRecognizer(capTap)
        modeCapsule.isUserInteractionEnabled = true

        modeIcon.tintColor = yellow
        if #available(iOS 13.0, *) { modeIcon.image = UIImage(systemName: "camera.aperture") }
        modeCapsule.addSubview(modeIcon)

        modeTitle.text = "灵图人像构图"
        modeTitle.font = UIFont.systemFont(ofSize: 13, weight: .bold)
        modeTitle.textColor = yellow
        modeCapsule.addSubview(modeTitle)

        // 副标题复用 guideTextLabel（底层 updateGuideText 会改它的文字）
        guideTextLabel.text = "识别人物，引导距离与姿势"
        guideTextLabel.font = UIFont.systemFont(ofSize: 11, weight: .medium)
        guideTextLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        modeCapsule.addSubview(guideTextLabel)

        modeArrow.tintColor = UIColor.white.withAlphaComponent(0.7)
        if #available(iOS 13.0, *) { modeArrow.image = UIImage(systemName: "chevron.down") }
        modeCapsule.addSubview(modeArrow)

        // aiBadge 隐藏但保留（底层/校验引用，无视觉）
        aiBadge.alpha = 0
        aiBadge.text = "✦ AI构图"
        previewBox.addSubview(aiBadge)

        // ===== 取景区左上角闪光灯圆钮 / 右上角设置圆钮 =====
        roundBtn(flashBtn, symbol: "bolt.slash.fill")
        topBtnAction(flashBtn, #selector(toggleFlash))
        previewBox.addSubview(flashBtn)

        roundBtn(settingsBtn, symbol: "gearshape.fill")
        topBtnAction(settingsBtn, #selector(openSettings))
        previewBox.addSubview(settingsBtn)

        // ===== "选姿势"胶囊（取景区中上）=====
        poseBtn.setTitle("⌖ 选姿势", for: .normal)
        poseBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        poseBtn.tintColor = .white
        poseBtn.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        poseBtn.layer.cornerRadius = 16
        topBtnAction(poseBtn, #selector(openPoseLibrary))
        previewBox.addSubview(poseBtn)

        // ===== 姿势参考图浮层（半透明，位于构图线之下、取景画面之上）=====
        poseRefView.isHidden = true
        poseRefView.backgroundColor = UIColor.clear
        poseRefView.layer.cornerRadius = 12
        poseRefView.layer.borderWidth = 1.5
        poseRefView.layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        poseRefView.clipsToBounds = true
        poseRefImg.contentMode = .scaleAspectFit
        poseRefImg.alpha = 0.62
        poseRefView.addSubview(poseRefImg)
        previewBox.insertSubview(poseRefView, belowSubview: overlayView)
        poseRefCloseBtn.setTitle("✕ 收起参考图", for: .normal)
        poseRefCloseBtn.titleLabel?.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        poseRefCloseBtn.tintColor = .white
        poseRefCloseBtn.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        poseRefCloseBtn.layer.cornerRadius = 14
        poseRefCloseBtn.addTarget(self, action: #selector(closePoseRef), for: .touchUpInside)
        poseRefCloseBtn.isHidden = true
        previewBox.addSubview(poseRefCloseBtn)

        // ===== 焦距 .5 / 1x / 2 / 3 =====
        view.addSubview(zoomCapsule)
        zoomCapsule.backgroundColor = UIColor.clear
        for (i, z) in ["0.5", "1x", "2", "3"].enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(z, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            b.tag = i
            b.addTarget(self, action: #selector(tapZoom(_:)), for: .touchUpInside)
            zoomCapsule.addSubview(b)
            zoomButtons.append(b)
        }

        // ===== 工具栏行：选择主体 / 调色盘 / 比例 / 翻转 =====
        view.addSubview(toolRow)
        toolRow.axis = .horizontal
        toolRow.distribution = .equalSpacing
        toolRow.alignment = .center

        toolItem(selectSubjectBtn, title: "选择主体", symbol: "person.crop.square")
        topBtnAction(selectSubjectBtn, #selector(selectSubject))
        toolRow.addArrangedSubview(selectSubjectBtn)

        toolItem(paletteBtn, title: "调色盘", symbol: "square.grid.2x2.fill")
        topBtnAction(paletteBtn, #selector(openFilterPanel))
        toolRow.addArrangedSubview(paletteBtn)

        toolItem(ratioBtn, title: "3:4", symbol: "rectangle")
        topBtnAction(ratioBtn, #selector(changeRatio))
        toolRow.addArrangedSubview(ratioBtn)

        toolItem(flipBtn, title: "翻转", symbol: "arrow.triangle.2.circlepath.circle.fill")
        topBtnAction(flipBtn, #selector(flip))
        toolRow.addArrangedSubview(flipBtn)

        // ===== 快门行：滤镜球 / 大白圆快门 / AI构图 =====
        view.addSubview(filterBallBtn)
        if #available(iOS 13.0, *) {
            filterBallBtn.setImage(UIImage(systemName: "camera.filters"), for: .normal)
        }
        filterBallBtn.tintColor = .white
        filterBallBtn.backgroundColor = UIColor(white: 0.28, alpha: 1)
        filterBallBtn.layer.cornerRadius = 22
        topBtnAction(filterBallBtn, #selector(openFilterPanel))

        view.addSubview(shutterButton)
        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 3
        shutterButton.layer.borderColor = UIColor.clear.cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)

        view.addSubview(aiComposeBtn)
        aiComposeBtn.setTitle("✦ AI构图", for: .normal)
        aiComposeBtn.titleLabel?.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        aiComposeBtn.tintColor = .white
        topBtnAction(aiComposeBtn, #selector(tapAICompose))

        // ===== 底部导航：相册 / 相机（居中） =====
        view.addSubview(bottomTabs)
        bottomTabs.axis = .horizontal
        bottomTabs.distribution = .equalSpacing
        bottomTabs.alignment = .center

        // 相册（带最近一张缩略图）
        albumBtn.backgroundColor = UIColor(white: 0.2, alpha: 1)
        albumBtn.layer.cornerRadius = 7
        albumBtn.clipsToBounds = true
        albumBtn.addSubview(albumThumb)
        albumThumb.contentMode = .scaleAspectFill
        albumThumb.clipsToBounds = true
        albumThumb.backgroundColor = UIColor(white: 0.25, alpha: 1)
        topBtnAction(albumBtn, #selector(openAlbum))
        bottomTabs.addArrangedSubview(albumBtn)
        loadAlbumThumb()

        tabItem(cameraTabBtn, title: "相机", symbol: "camera.fill", tag: 1)
        bottomTabs.addArrangedSubview(cameraTabBtn)

        // 提示气泡
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)

        // 所有参与约束的控件先关掉 autoresizing
        let all: [UIView] = [previewBox, overlayView, flashView, modeCapsule, modeIcon, modeTitle,
                             guideTextLabel, modeArrow, aiBadge, flashBtn, settingsBtn, poseBtn,
                             zoomCapsule, toolRow, selectSubjectBtn, paletteBtn, ratioBtn, flipBtn,
                             filterBallBtn, shutterButton, aiComposeBtn, bottomTabs, albumBtn,
                             albumThumb, cameraTabBtn, hintLabel]
        all.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        let sa = view.safeAreaLayoutGuide
        var cs: [NSLayoutConstraint] = [
            // 取景铺满
            previewBox.topAnchor.constraint(equalTo: view.topAnchor),
            previewBox.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewBox.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            aiBadge.topAnchor.constraint(equalTo: sa.topAnchor, constant: 8),
            aiBadge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            aiBadge.widthAnchor.constraint(equalToConstant: 1),
            aiBadge.heightAnchor.constraint(equalToConstant: 1),

            // 顶部模式胶囊（居中）
            modeCapsule.topAnchor.constraint(equalTo: sa.topAnchor, constant: 10),
            modeCapsule.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            modeCapsule.heightAnchor.constraint(equalToConstant: 42),
            modeCapsule.widthAnchor.constraint(equalToConstant: 320),
            modeIcon.leadingAnchor.constraint(equalTo: modeCapsule.leadingAnchor, constant: 12),
            modeIcon.centerYAnchor.constraint(equalTo: modeCapsule.centerYAnchor),
            modeIcon.widthAnchor.constraint(equalToConstant: 22),
            modeIcon.heightAnchor.constraint(equalToConstant: 22),
            modeTitle.leadingAnchor.constraint(equalTo: modeIcon.trailingAnchor, constant: 8),
            modeTitle.topAnchor.constraint(equalTo: modeCapsule.topAnchor, constant: 5),
            modeTitle.heightAnchor.constraint(equalToConstant: 16),
            guideTextLabel.leadingAnchor.constraint(equalTo: modeTitle.leadingAnchor),
            guideTextLabel.topAnchor.constraint(equalTo: modeTitle.bottomAnchor, constant: 1),
            guideTextLabel.trailingAnchor.constraint(equalTo: modeArrow.leadingAnchor, constant: -6),
            guideTextLabel.heightAnchor.constraint(equalToConstant: 14),
            modeArrow.trailingAnchor.constraint(equalTo: modeCapsule.trailingAnchor, constant: -12),
            modeArrow.centerYAnchor.constraint(equalTo: modeCapsule.centerYAnchor),
            modeArrow.widthAnchor.constraint(equalToConstant: 12),
            modeArrow.heightAnchor.constraint(equalToConstant: 12),

            // 取景区左上闪光灯 / 右上设置（胶囊下方）
            flashBtn.topAnchor.constraint(equalTo: modeCapsule.bottomAnchor, constant: 12),
            flashBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            flashBtn.widthAnchor.constraint(equalToConstant: 38),
            flashBtn.heightAnchor.constraint(equalToConstant: 38),
            settingsBtn.topAnchor.constraint(equalTo: modeCapsule.bottomAnchor, constant: 12),
            settingsBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            settingsBtn.widthAnchor.constraint(equalToConstant: 38),
            settingsBtn.heightAnchor.constraint(equalToConstant: 38),

            // "选姿势"胶囊（取景区中上）
            poseBtn.topAnchor.constraint(equalTo: modeCapsule.bottomAnchor, constant: 12),
            poseBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            poseBtn.widthAnchor.constraint(equalToConstant: 96),
            poseBtn.heightAnchor.constraint(equalToConstant: 32),

            // 焦距胶囊
            zoomCapsule.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            zoomCapsule.bottomAnchor.constraint(equalTo: toolRow.topAnchor, constant: -14),
            zoomCapsule.heightAnchor.constraint(equalToConstant: 36),
            zoomCapsule.widthAnchor.constraint(equalToConstant: 190),

            // 工具栏行（快门行上方）
            toolRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            toolRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            toolRow.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -18),
            toolRow.heightAnchor.constraint(equalToConstant: 44),
            selectSubjectBtn.widthAnchor.constraint(equalToConstant: 60),
            selectSubjectBtn.heightAnchor.constraint(equalToConstant: 44),
            paletteBtn.widthAnchor.constraint(equalToConstant: 60),
            paletteBtn.heightAnchor.constraint(equalToConstant: 44),
            ratioBtn.widthAnchor.constraint(equalToConstant: 60),
            ratioBtn.heightAnchor.constraint(equalToConstant: 44),
            flipBtn.widthAnchor.constraint(equalToConstant: 60),
            flipBtn.heightAnchor.constraint(equalToConstant: 44),

            // 快门行：滤镜球 / 大白圆快门 / AI构图
            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 76),
            shutterButton.heightAnchor.constraint(equalToConstant: 76),
            shutterButton.bottomAnchor.constraint(equalTo: bottomTabs.topAnchor, constant: -12),
            filterBallBtn.centerXAnchor.constraint(equalTo: view.leadingAnchor, constant: 62),
            filterBallBtn.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            filterBallBtn.widthAnchor.constraint(equalToConstant: 44),
            filterBallBtn.heightAnchor.constraint(equalToConstant: 44),
            aiComposeBtn.centerXAnchor.constraint(equalTo: view.trailingAnchor, constant: -64),
            aiComposeBtn.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            aiComposeBtn.widthAnchor.constraint(equalToConstant: 100),
            aiComposeBtn.heightAnchor.constraint(equalToConstant: 40),

            // 底部导航（相册 / 相机，居中对称）
            bottomTabs.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomTabs.widthAnchor.constraint(equalToConstant: 180),
            bottomTabs.bottomAnchor.constraint(equalTo: sa.bottomAnchor, constant: -6),
            bottomTabs.heightAnchor.constraint(equalToConstant: 52),
            albumBtn.widthAnchor.constraint(equalToConstant: 40),
            albumBtn.heightAnchor.constraint(equalToConstant: 40),
            albumThumb.topAnchor.constraint(equalTo: albumBtn.topAnchor),
            albumThumb.leadingAnchor.constraint(equalTo: albumBtn.leadingAnchor),
            albumThumb.trailingAnchor.constraint(equalTo: albumBtn.trailingAnchor),
            albumThumb.bottomAnchor.constraint(equalTo: albumBtn.bottomAnchor),
            cameraTabBtn.widthAnchor.constraint(equalToConstant: 52),
            cameraTabBtn.heightAnchor.constraint(equalToConstant: 52),

            // 提示
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: zoomCapsule.topAnchor, constant: -12)
        ]
        // 焦距 4 等分
        for (i, b) in zoomButtons.enumerated() {
            cs.append(b.topAnchor.constraint(equalTo: zoomCapsule.topAnchor))
            cs.append(b.bottomAnchor.constraint(equalTo: zoomCapsule.bottomAnchor))
            cs.append(b.widthAnchor.constraint(equalToConstant: 44))
            cs.append(b.leadingAnchor.constraint(equalTo: zoomCapsule.leadingAnchor, constant: 3 + CGFloat(i) * 46))
        }
        NSLayoutConstraint.activate(cs)
        refreshAll()
    }

    // 圆钮样式（左上闪光灯 / 右上设置）
    private func roundBtn(_ b: UIButton, symbol: String) {
        if #available(iOS 13.0, *) { b.setImage(UIImage(systemName: symbol), for: .normal) }
        b.tintColor = .white
        b.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        b.layer.cornerRadius = 19
        b.clipsToBounds = true
    }

    // 工具栏图标+文字（图上文下）
    private func toolItem(_ b: UIButton, title: String, symbol: String) {
        if #available(iOS 13.0, *) { b.setImage(UIImage(systemName: symbol), for: .normal) }
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = UIFont.systemFont(ofSize: 10, weight: .medium)
        b.tintColor = .white
        b.setTitleColor(.white, for: .normal)
        b.contentHorizontalAlignment = .center
        b.imageView?.contentMode = .scaleAspectFit
        b.contentEdgeInsets = UIEdgeInsets(top: 2, left: 0, bottom: -14, right: 0)
        b.titleEdgeInsets = UIEdgeInsets(top: 16, left: -20, bottom: 0, right: 0)
    }

    // 底部五宫格项
    private func tabItem(_ b: UIButton, title: String, symbol: String, tag: Int) {
        b.tag = tag
        if #available(iOS 13.0, *) { b.setImage(UIImage(systemName: symbol), for: .normal) }
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = UIFont.systemFont(ofSize: 10, weight: .medium)
        b.tintColor = UIColor.white.withAlphaComponent(0.65)
        b.setTitleColor(UIColor.white.withAlphaComponent(0.65), for: .normal)
        b.contentEdgeInsets = UIEdgeInsets(top: 2, left: 0, bottom: -12, right: 0)
        b.titleEdgeInsets = UIEdgeInsets(top: 14, left: -18, bottom: 0, right: 0)
    }

    private func topIconBtn(_ b: UIButton, symbol: String) {
        if #available(iOS 13.0, *) { b.setImage(UIImage(systemName: symbol), for: .normal) }
        b.tintColor = .white
        b.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        b.layer.cornerRadius = 17
        b.clipsToBounds = true
    }
    private func topBtnAction(_ b: UIButton, _ a: Selector) {
        b.addTarget(self, action: a, for: .touchUpInside)
    }

    private func loadAlbumThumb() {
        // 延迟到进入相机之后再读，避免阻塞/崩溃在启动关键路径；只在已授权时读，不主动弹权限框
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let s = self else { return }
            if #available(iOS 14.0, *) {
                let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                guard st == .authorized || st == .limited else { return }
            } else {
                guard PHPhotoLibrary.authorizationStatus() == .authorized else { return }
            }
            s.fetchLatestThumb()
        }
    }
    private func fetchLatestThumb() {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 1
        let res = PHAsset.fetchAssets(with: .image, options: opts)
        guard let asset = res.firstObject else { return }
        let imgMgr = PHImageManager.default()
        let req = PHImageRequestOptions(); req.isSynchronous = false; req.deliveryMode = .fastFormat
        imgMgr.requestImage(for: asset, targetSize: CGSize(width: 100, height: 100), contentMode: .aspectFill, options: req) { [weak self] img, _ in
            if let img = img { DispatchQueue.main.async { self?.albumThumb.image = img } }
        }
    }

    private func refreshAll() {
        // 顶部模式胶囊文案（炅图：灵图人像构图 / 风景构图 / 通用构图）
        switch composeMode {
        case 0:
            modeTitle.text = "灵图人像构图"
            if aiActive { guideTextLabel.text = "识别人物，引导距离与姿势" }
        case 1:
            modeTitle.text = "灵图风景构图"
            if aiActive { guideTextLabel.text = "长焦选主体，引导取景" }
        default:
            modeTitle.text = "灵图通用构图"
            if aiActive { guideTextLabel.text = "任意场景适用" }
        }
        if !aiActive { guideTextLabel.text = "AI 构图已关闭" }
        modeTitle.textColor = yellow

        // 构图模式 → 场景模式（底层检测依赖）
        switch composeMode {
        case 0: sceneMode = .portrait; nativeModeIndex = 4
        case 1: sceneMode = .scene;    nativeModeIndex = 5
        default: sceneMode = .object;  nativeModeIndex = 3
        }

        // 变焦高亮
        for (i, b) in zoomButtons.enumerated() {
            b.setTitleColor(i == zoomIndex ? yellow : UIColor.white.withAlphaComponent(0.7), for: .normal)
            b.backgroundColor = i == zoomIndex ? UIColor.white.withAlphaComponent(0.16) : UIColor.clear
            b.layer.cornerRadius = 12
        }

        // AI 状态：overlay 开关 + 按钮高亮
        overlayView.aiOn = aiActive
        aiComposeBtn.setTitleColor(aiActive ? yellow : UIColor.white.withAlphaComponent(0.6), for: .normal)
        aiComposeBtn.tintColor = aiActive ? yellow : UIColor.white.withAlphaComponent(0.6)
        aiBadge.text = aiActive ? "✦ AI构图" : "AI 已关"

        // 比例按钮
        ratioBtn.setTitle(ratioLabels[ratioIndex], for: .normal)

        // 底部相机 tab 常亮（高亮黄）
        cameraTabBtn.tintColor = yellow
        cameraTabBtn.setTitleColor(yellow, for: .normal)

        // 快门外观
        shutterButton.backgroundColor = .white
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
        overlayView.setNeedsDisplay()
    }

    // MARK: 原生按钮功能
    @objc private func toggleFlash() {
        if isFront {
            showHint("前置摄像头无闪光灯")
        } else {
            guard let dev = currentInput?.device, dev.hasTorch else { showHint("此设备无闪光灯"); return }
            do {
                try dev.lockForConfiguration()
                dev.torchMode = dev.torchMode == .on ? .off : .on
                dev.unlockForConfiguration()
                showHint(dev.torchMode == .on ? "闪光灯已开" : "闪光灯已关")
                if #available(iOS 13.0, *) {
                    flashBtn.setImage(UIImage(systemName: dev.torchMode == .on ? "bolt.fill" : "bolt.slash.fill"), for: .normal)
                }
            } catch { showHint("闪光灯不可用") }
        }
    }
    @objc private func toggleTimer() {
        timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
        refreshAll()
        showHint(timerSeconds == 0 ? "定时关闭" : "定时 \(timerSeconds) 秒")
    }
    @objc private func toggleRAW() {
        rawOn = !rawOn
        refreshAll()
        showHint(rawOn ? "RAW 已开" : "RAW 已关")
    }
    @objc private func toggleLive() {
        liveOn = !liveOn
        refreshAll()
        showHint(liveOn ? "实况照片已开" : "实况照片已关")
    }
    @objc private func adjustExposure() {
        let ac = UIAlertController(title: "曝光补偿", message: "点选亮度档位", preferredStyle: .actionSheet)
        for ev in ["-1.0", "-0.5", "0.0", "+0.5", "+1.0"] {
            ac.addAction(UIAlertAction(title: ev, style: .default) { [weak self] _ in
                self?.applyExposure(Float(ev) ?? 0)
            })
        }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        ac.popoverPresentationController?.sourceView = self.view
        present(ac, animated: true)
    }
    private func applyExposure(_ ev: Float) {
        guard let dev = currentInput?.device else { return }
        do {
            try dev.lockForConfiguration()
            if dev.isExposureModeSupported(.continuousAutoExposure) {
                dev.exposureMode = .continuousAutoExposure
                dev.setExposureTargetBias(ev, completionHandler: nil)
            }
            dev.unlockForConfiguration()
        } catch { }
    }
    @objc private func toggleExtraTools() {
        showHint("更多设置：点右上角齿轮")
    }
    @objc private func toggleGrid() {
        overlayView.showGrid = !overlayView.showGrid
        overlayView.setNeedsDisplay()
        refreshAll()
        showHint(overlayView.showGrid ? "九宫格已开" : "九宫格已关")
    }
    @objc private func toggleLevel() {
        // 水平仪：切换陀螺仪水平环显示（真功能）
        overlayView.showLevelRing = !overlayView.showLevelRing
        overlayView.setNeedsDisplay()
        refreshAll()
        showHint(overlayView.showLevelRing ? "水平环已开：把倾斜线摆平" : "水平环已关")
    }
    @objc private func toggleGolden() {
        overlayView.showGolden = !overlayView.showGolden
        overlayView.setNeedsDisplay()
        refreshAll()
        showHint(overlayView.showGolden ? "黄金分割线已开" : "黄金分割线已关")
    }
    @objc private func toggleLevelRing() {
        // 与水平仪同一开关，提供第二个入口
        toggleLevel()
    }
    @objc private func openPoseLibrary() {
        // 炅图样式：底部弹出的「推荐姿势」卡片（选姿势 → 大图 + 要点 → 可叠加参考图照着摆）
        let sheet = UIHostingController(rootView: PoseSheetView(
            mode: sceneMode,
            onClose: { [weak self] in self?.dismiss(animated: true) },
            onPick: { [weak self] item in self?.applyPoseRef(item) }
        ))
        sheet.modalPresentationStyle = .overFullScreen
        sheet.view.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        present(sheet, animated: true)
    }
    private func applyPoseRef(_ item: PoseItem) {
        guard let img = loadBundledImage(item.photo) else { return }
        poseRefImg.image = img
        poseRefView.isHidden = false
        poseRefCloseBtn.isHidden = false
        poseRefOn = true
        showHint("已载入「\(item.title)」参考图，照着摆")
    }
    @objc private func closePoseRef() {
        poseRefView.isHidden = true
        poseRefCloseBtn.isHidden = true
        poseRefImg.image = nil
        poseRefOn = false
    }
    @objc private func toggleAI() {
        aiActive = !aiActive
        if !aiActive { overlayView.result = GuideResult() }
        refreshAll()
        showHint(aiActive ? "AI 构图已开" : "AI 构图已关")
    }

    // ===== 炅图新增交互 =====
    @objc private func tapModeCapsule() {
        let ac = UIAlertController(title: "选择构图模式", message: nil, preferredStyle: .actionSheet)
        let opts = [(0, "人像构图", "灵图摄影师 Lumi · 识别人物，引导距离与姿势"),
                    (1, "风景构图", "风景摄影师 Vista · 长焦选主体，引导取景"),
                    (2, "通用构图", "任意场景适用")]
        for (tag, title, sub) in opts {
            ac.addAction(UIAlertAction(title: title + " — " + sub, style: .default) { [weak self] _ in
                self?.selectComposeMode(tag)
            })
        }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        ac.popoverPresentationController?.sourceView = modeCapsule
        present(ac, animated: true)
    }
    private func selectComposeMode(_ m: Int) {
        composeMode = m
        smoothInit = false
        overlayView.result = GuideResult()
        overlayView.horizonY = nil
        guideTextLabel.text = m == 0 ? "识别人物，引导距离与姿势" : (m == 1 ? "长焦选主体，引导取景" : "任意场景适用")
        refreshAll()
        showHint(["已切到「人像构图」", "已切到「风景构图」", "已切到「通用构图」"][m])
    }
    @objc private func openSettings() {
        let ac = UIAlertController(title: "拍摄设置", message: nil, preferredStyle: .actionSheet)
        ac.addAction(UIAlertAction(title: overlayView.showGrid ? "✓ 九宫格" : "九宫格", style: .default) { [weak self] _ in self?.toggleGrid() })
        ac.addAction(UIAlertAction(title: overlayView.showGolden ? "✓ 黄金分割线" : "黄金分割线", style: .default) { [weak self] _ in self?.toggleGolden() })
        ac.addAction(UIAlertAction(title: overlayView.showLevelRing ? "✓ 水平环" : "水平环", style: .default) { [weak self] _ in self?.toggleLevel() })
        ac.addAction(UIAlertAction(title: timerSeconds == 0 ? "定时拍摄" : "定时 \(timerSeconds) 秒（点关闭）", style: .default) { [weak self] _ in self?.toggleTimer() })
        ac.addAction(UIAlertAction(title: "曝光补偿", style: .default) { [weak self] _ in self?.adjustExposure() })
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        ac.popoverPresentationController?.sourceView = settingsBtn
        present(ac, animated: true)
    }
    @objc private func selectSubject() {
        showHint(aiActive ? "已开启主体识别，把主体放进取景区" : "请先打开 AI 构图")
    }
    @objc private func openFilterPanel() {
        let panel = UIHostingController(rootView: FilterPanelView(onClose: { [weak self] in
            self?.dismiss(animated: true)
        }))
        panel.modalPresentationStyle = .overFullScreen
        panel.view.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        present(panel, animated: true)
    }
    @objc private func changeRatio() {
        ratioIndex = (ratioIndex + 1) % ratioLabels.count
        refreshAll()
        showHint("出片比例：\(ratioLabels[ratioIndex])")
    }
    @objc private func tapAICompose() {
        toggleAI()
    }
    @objc private func tapZoom(_ sender: UIButton) {
        zoomIndex = sender.tag
        refreshAll()
        applyZoom()
    }
    private func applyZoom() {
        guard let dev = currentInput?.device else { return }
        let factors: [CGFloat] = [0.5, 1.0, 2.0, 3.0]
        let target = factors[zoomIndex]
        let clamped = max(dev.minAvailableVideoZoomFactor, min(dev.maxAvailableVideoZoomFactor, target))
        do {
            try dev.lockForConfiguration()
            dev.videoZoomFactor = clamped
            dev.unlockForConfiguration()
        } catch { }
    }
    @objc private func tapNativeMode(_ sender: UIButton) {
        if isRecording && sender.tag != 2 { movieOutput.stopRecording(); isRecording = false }
        nativeModeIndex = sender.tag
        smoothInit = false
        overlayView.result = GuideResult()
        if sender.tag != 5 { overlayView.horizonY = nil }   // 非全景清除地平线
        guideTextLabel.text = "把主体放进取景区"
        refreshAll()
        let names = ["动作", "电影效果", "视频", "照片", "人像", "全景"]
        if sender.tag < names.count { showHint("已切到「\(names[sender.tag])」模式") }
    }
    @objc private func openAlbum() {
        let pick = UIImagePickerController()
        pick.sourceType = .photoLibrary
        pick.delegate = self
        pick.allowsEditing = false
        present(pick, animated: true)
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
        guard let img = info[.originalImage] as? UIImage else { picker.dismiss(animated: true); return }
        picker.dismiss(animated: true) { [weak self] in
            guard let s = self else { return }
            let analysis = CompositionAnalyzer.shared.analyze(img, mode: s.sceneMode, tilt: 0)
            let result = UIHostingController(rootView: AnalysisView(
                image: img, analysis: analysis,
                onRetake: { self?.dismiss(animated: true) },
                onSave: { self?.dismiss(animated: true) },
                onEdit: {
                    guard let self = self else { return }
                    let edit = UIHostingController(rootView: ProEditView(
                        source: img, mode: self.sceneMode,
                        onSave: { out in
                            UIImageWriteToSavedPhotosAlbum(out, self, #selector(self.imageSaved(_:didFinishSavingWithError:contextInfo:)), nil)
                        },
                        onCancel: { self.dismiss(animated: true) }
                    ))
                    edit.modalPresentationStyle = .fullScreen
                    self.present(edit, animated: true)
                }
            ))
            result.modalPresentationStyle = .fullScreen
            s.present(result, animated: true)
        }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }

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
        // 视频模式：点一下开始/停止录制
        if nativeModeIndex == 2 {
            toggleRecording()
            return
        }
        if timerSeconds > 0 {
            countdownLeft = timerSeconds
            countdownTimer?.invalidate()
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                if self.countdownLeft <= 0 {
                    t.invalidate(); self.doFlashAndCapture()
                } else {
                    self.showHint("\(self.countdownLeft)")
                    self.countdownLeft -= 1
                }
            }
        } else {
            doFlashAndCapture()
        }
    }
    private func doFlashAndCapture() {
        if nativeModeIndex != 2 {
            flashView.alpha = 0.9
            UIView.animate(withDuration: 0.3) { self.flashView.alpha = 0 }
        }
        capturePhoto()
    }

    // MARK: 视频录制
    @objc private func toggleRecording() {
        guard isConfigured else { showHint("相机还没准备好"); return }
        if isRecording {
            movieOutput.stopRecording()
        } else {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("poseguide_\(Int(Date().timeIntervalSince1970)).mov")
            try? FileManager.default.removeItem(at: url)
            recordingURL = url
            sessionQueue.async { [weak self] in
                guard let s = self else { return }
                // 懒加载麦克风（只在真正录制时碰，失败则静音录制，不影响视频）
                if s.audioInput == nil {
                    s.session.beginConfiguration()
                    if let audioDev = AVCaptureDevice.default(for: .audio),
                       let aIn = try? AVCaptureDeviceInput(device: audioDev),
                       s.session.canAddInput(aIn) {
                        s.session.addInput(aIn)
                        s.audioInput = aIn
                    }
                    s.session.commitConfiguration()
                }
                s.movieOutput.startRecording(to: url, recordingDelegate: s)
            }
            isRecording = true
            refreshAll()
            showHint("● 录制中，再点一次结束")
        }
    }
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.isRecording = false
            s.refreshAll()
            if error == nil {
                UISaveVideoAtPathToSavedPhotosAlbum(outputFileURL.path, s, #selector(s.videoSaved(_:didFinishSavingWithError:contextInfo:)), nil)
            } else {
                s.showHint("录制失败：\(error!.localizedDescription)")
            }
        }
    }
    @objc private func videoSaved(_ path: String, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        DispatchQueue.main.async { [weak self] in
            self?.showHint(error == nil ? "✓ 视频已保存到相册" : "没相册权限，去设置允许")
        }
    }
    private func showHint(_ text: String) {
        hintWork?.cancel()
        hintLabel.text = text
        hintLabel.alpha = 1
        let item = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.hintLabel.alpha = 0 }
        }
        hintWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    // MARK: 相机配置（保留）
    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: reconfigureCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in if ok { self?.reconfigureCamera() } }
        default: showHint("请在设置中允许使用相机")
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
                    if #available(iOS 13.0, *) { self.photoOutput.maxPhotoQualityPrioritization = .balanced }
                }
                if self.session.canAddOutput(self.videoOutput) {
                    self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    self.videoOutput.alwaysDiscardsLateVideoFrames = true
                    self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                    self.session.addOutput(self.videoOutput)
                }
                // 视频录制输出（麦克风在真正开始录制时才懒加载，避免影响相机启动）
                if self.session.canAddOutput(self.movieOutput) {
                    self.session.addOutput(self.movieOutput)
                }
                self.isConfigured = true
            }
            if let cur = self.currentInput { self.session.removeInput(cur) }
            if self.session.canAddInput(input) { self.session.addInput(input); self.currentInput = input }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    private func stopSession() {
        sessionQueue.async { [weak self] in guard let s = self, s.session.isRunning else { return }; s.session.stopRunning() }
    }
    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let s = self, !s.session.isRunning && s.isConfigured else { return }
            s.session.startRunning()
        }
    }
    private func observeLife() {
        NotificationCenter.default.addObserver(self, selector: #selector(appResign), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    @objc private func appResign() { stopSession() }
    @objc private func appActive() { startSession() }

    // MARK: 逐帧检测（保留）
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard aiActive else { return }
        frameCounter += 1
        if frameCounter % 2 != 0 { return }
        switch sceneMode {
        case .object: detectPhoto(sampleBuffer)
        case .portrait: detectPortrait(sampleBuffer)
        case .scene: detectScene()
        }
    }
    // 平滑状态：逐帧检测结果做指数移动平均，消除黄点/框抖动
    private var smoothCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var smoothBox: CGRect = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.35)
    private var smoothInit = false

    // 运动门控（炅图 BodyMotionGate）：人物大幅移动时暂停引导更新，避免框乱跳
    private var lastGateCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var gateHoldUntil: TimeInterval = 0
    private var motionGateOn = true

    // 地平线检测（炅图 landscape_horizon）：周期性在风景模式做静态检测
    private var horizonCheckCounter = 0

    private func makeResult(subject: CGPoint, hasSubject: Bool, extraGood: Bool, box: CGRect = .zero) -> GuideResult {
        var r = GuideResult()
        r.hasSubject = hasSubject
        r.subject = subject
        r.subjectBox = box
        return r
    }

    /// 各模式的固定推荐构图框（归一化）。
    /// 人像自拍→居中锚定人像圈（对标炅图 _anchorPortraitRing）；后置拍别人→左三分点竖框；
    /// 风景→下三分之一横线带；物品→居中方框
    private func targetBoxFor(_ mode: SceneMode) -> CGRect {
        switch mode {
        case .portrait:
            // 前置自拍：人天然在画面中央，推荐框居中放宽，进框即绿（炅图人像锚定圈 + 距离建议）
            if isFront {
                return CGRect(x: 0.28, y: 0.14, width: 0.44, height: 0.62)
            }
            // 后置拍别人：主体放左三分点，竖构图
            return CGRect(x: 0.13, y: 0.18, width: 0.26, height: 0.54)
        case .scene:
            // 风景：地平线落在下三分之一，推荐一个横向区域
            return CGRect(x: 0.10, y: 0.54, width: 0.80, height: 0.14)
        case .object:
            // 物品：居中方框（收紧尺寸）
            return CGRect(x: 0.34, y: 0.32, width: 0.32, height: 0.36)
        }
    }
    private func targetTitleFor(_ mode: SceneMode) -> String {
        switch mode {
        case .portrait: return "人物放这里"
        case .scene: return "地平线放这里"
        case .object: return "物品放这里"
        }
    }

    private func publish(_ r: GuideResult) {
        var out = r
        // 原始检测框面积（只用于"太小/太满"判断，不参与绘制）
        let rawArea = r.subjectBox.width * r.subjectBox.height

        // 快跟平滑：位移大时快速跟随、微动时轻度平滑，兼顾跟手与稳定
        if r.hasSubject {
            // 运动门控（炅图 BodyMotionGate）：仅极快甩动时短暂抑制，正常移动不再冻结
            let now = Date().timeIntervalSince1970
            let jump = hypot(r.subject.x - lastGateCenter.x, r.subject.y - lastGateCenter.y)
            if motionGateOn && jump > 0.22 && now > gateHoldUntil {
                gateHoldUntil = now + 0.12
            }
            let holding = now < gateHoldUntil
            if !smoothInit {
                smoothCenter = r.subject
                smoothInit = true
            } else {
                let dx = r.subject.x - smoothCenter.x
                let dy = r.subject.y - smoothCenter.y
                let dist = hypot(dx, dy)
                // 死区：微小抖动直接忽略，不累积
                if dist > 0.002 {
                    // 自适应 α：大幅移动快跟，小幅微动轻平滑；门控期也保持跟随，不卡死
                    let a: CGFloat = holding ? 0.30 : (dist > 0.05 ? 0.65 : (dist > 0.015 ? 0.45 : 0.30))
                    smoothCenter.x += dx * a
                    smoothCenter.y += dy * a
                }
            }
            lastGateCenter = r.subject
            out.subject = smoothCenter
            // 主体框用固定尺寸（以推荐框为基准），只跟随中心移动，尺寸恒定不跳、不占满全屏
            let ts = targetBoxFor(sceneMode)
            let w = ts.width * 1.05, h = ts.height * 1.05
            out.subjectBox = CGRect(x: smoothCenter.x - w/2, y: smoothCenter.y - h/2, width: w, height: h)
        } else {
            smoothInit = false
        }

        // 固定推荐框 + 标题
        let tb = targetBoxFor(sceneMode)
        out.targetBox = tb
        out.title = targetTitleFor(sceneMode)

        // 生成明确文字建议
        if sceneMode == .scene {
            // 风景：只看水平角，给明确的转向建议
            let t = deviceTilt
            if abs(t) <= 3 {
                out.ready = true
                out.advice = "✓ 画面水平，可以拍了"
            } else if t > 0 {
                out.advice = "画面右低左高 \(Int(abs(t)))°，把手机往右转平"
            } else {
                out.advice = "画面左低右高 \(Int(abs(t)))°，把手机往左转平"
            }
        } else if !out.hasSubject {
            out.advice = "还没找到主体，把\(sceneMode == .portrait ? "人" : "物品")放进画面"
        } else {
            let c = out.subject
            let tc = CGPoint(x: tb.midX, y: tb.midY)
            let dx = c.x - tc.x, dy = c.y - tc.y
            // 到位容差放宽到框宽的 60%，进框即绿；面积只给距离建议，不卡住到位
            let inX = abs(dx) < tb.width * 0.60
            let inY = abs(dy) < tb.height * 0.60
            let area = rawArea
            let who = sceneMode == .portrait ? "人" : "物品"
            if inX && inY {
                out.ready = true
                // 炅图 DistanceAdvisor：位置对了再给远近建议，但不影响绿色到位
                if area < 0.05 {
                    out.advice = "✓ 位置对了，离近一点更好"
                } else if area > 0.75 {
                    out.advice = "✓ 位置对了，退后一点更好"
                } else {
                    out.advice = "✓ 位置很好，可以拍了"
                }
            } else if abs(dx) >= tb.width * 0.60 {
                // 相机光学：手机往右移 → 画面里的人往左移；反之亦然（方向不能反）
                out.advice = dx > 0 ? "往右移手机，让\(who)靠左" : "往左移手机，让\(who)靠右"
            } else if dy > tb.height * 0.60 {
                // 人偏下（y 大）→ 想让人往上移 → 手机往下放低
                out.advice = "把手机放低一点"
            } else {
                // 人偏上（y 小）→ 想让人往下移 → 手机往上抬高
                out.advice = "把手机抬高一点"
            }
        }
        out.desc = out.advice
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.overlayView.result = out
            s.overlayView.setNeedsDisplay()
            s.updateGuideText(out.advice, ready: out.ready)
        }
    }

    /// 更新取景区顶部的持续引导文字
    private func updateGuideText(_ text: String, ready: Bool) {
        guideTextLabel.text = text
        guideTextLabel.textColor = ready ? yellow : UIColor.white.withAlphaComponent(0.85)
        guideTextLabel.backgroundColor = UIColor.clear
    }
    private func detectPhoto(_ sb: CMSampleBuffer) {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        do { try handler.perform([request]) } catch { return }
        guard let obs = request.results?.first as? VNSaliencyImageObservation,
              let obj = obs.salientObjects?.first else {
            publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false)); return
        }
        let bb = obj.boundingBox
        let center = CGPoint(x: bb.midX, y: 1 - bb.midY)
        let area = bb.width * bb.height
        let uiBox = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
        publish(makeResult(subject: center, hasSubject: true, extraGood: area > 0.08 && area < 0.7, box: uiBox))
    }
    private func detectPortrait(_ sb: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        let bodyReq = VNDetectHumanBodyPoseRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([bodyReq, faceReq, saliencyReq])
        if let obs = bodyReq.results?.first as? VNHumanBodyPoseObservation,
           let dict = try? obs.recognizedPoints(.all) {
            func pt(_ n: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let p = dict[n], p.confidence > 0.2 else { return nil }
                return CGPoint(x: p.location.x, y: 1 - p.location.y)
            }
            var joints: [Int: CGPoint] = [:]
            for (i, name) in JOINT_ORDER.enumerated() { if let p = pt(name) { joints[i] = p } }
            let anchor = pt(.nose) ?? pt(.leftShoulder) ?? pt(.rightShoulder)
            if let a = anchor {
                let lx = pt(.leftShoulder), rx = pt(.rightShoulder)
                let center = (lx != nil && rx != nil) ? CGPoint(x: (lx!.x + rx!.x)/2, y: a.y) : a
                // 用骨架点外接框作为人体框（加一点边距）
                let xs = joints.values.map { $0.x }, ys = joints.values.map { $0.y }
                var bodyBox: CGRect = .zero
                if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                    bodyBox = CGRect(x: minX - 0.03, y: minY - 0.03,
                                     width: maxX - minX + 0.06, height: maxY - minY + 0.06)
                }
                var r = makeResult(subject: center, hasSubject: true, extraGood: true, box: bodyBox)
                r.poseJoints = joints
                publish(r); return
            }
        }
        if let face = (faceReq.results as? [VNFaceObservation])?.first {
            let b = face.boundingBox
            let c = CGPoint(x: b.midX, y: 1 - b.midY)
            let uiBox = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            publish(makeResult(subject: c, hasSubject: true, extraGood: b.width * b.height > 0.02, box: uiBox))
            return
        }
        if let sal = saliencyReq.results?.first as? VNSaliencyImageObservation,
           let obj = sal.salientObjects?.first {
            let b = obj.boundingBox
            let c = CGPoint(x: b.midX, y: 1 - b.midY)
            let uiBox = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            publish(makeResult(subject: c, hasSubject: true, extraGood: false, box: uiBox))
            return
        }
        publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
    }
    private func detectScene() {
        var r = GuideResult()
        r.hasSubject = true
        // 位置固定在推荐框中心，避免位置误判；风景引导只看水平角
        r.subject = CGPoint(x: 0.5, y: 0.61)
        r.tilt = deviceTilt
        r.ready = abs(deviceTilt) <= 3
        // 地平线检测：先用陀螺仪水平角给参考位置（下三分之一），有显著检测再修正
        horizonCheckCounter += 1
        if horizonCheckCounter % 30 == 1 {
            overlayView.horizonY = 0.62
        }
        publish(r)
    }
    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let s = self, let motion = m else { return }
            let g = motion.gravity
            let roll = atan2(Double(g.x), Double(-g.y)) * 180.0 / Double.pi
            s.deviceTilt = CGFloat(roll)
            // 水平环角度：横屏时取不同轴，保持与画面朝向一致
            let orientation = UIDevice.current.orientation
            var ringAngle = roll
            if orientation == .landscapeLeft { ringAngle = atan2(Double(g.y), Double(g.x)) * 180.0 / Double.pi }
            else if orientation == .landscapeRight { ringAngle = atan2(Double(-g.y), Double(-g.x)) * 180.0 / Double.pi }
            s.overlayView.levelAngle = CGFloat(ringAngle)
            if s.overlayView.showLevelRing { s.overlayView.setNeedsDisplay() }
        }
    }

    // MARK: 拍照（保留）
    private func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let s = self, s.session.isRunning, !s.isCapturing else { return }
            s.isCapturing = true
            s.photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: s)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        sessionQueue.async { [weak self] in self?.isCapturing = false }
        if let error = error {
            DispatchQueue.main.async { self.showHint("拍摄失败：\(error.localizedDescription)") }; return
        }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            DispatchQueue.main.async { self.showHint("照片处理失败") }; return
        }
        let mode = self.sceneMode
        let tilt = self.deviceTilt
        let wantPortrait = (self.nativeModeIndex == 4 || self.nativeModeIndex == 1)
        let filmMode = (self.nativeModeIndex == 1)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 人像 / 电影效果：人物清晰 + 背景虚化
            var finalImage = image
            var didBlur = false
            if wantPortrait, let blurred = PortraitRenderer.shared.renderPortrait(image) {
                finalImage = blurred
                didBlur = true
            }
            let analysis = CompositionAnalyzer.shared.analyze(finalImage, mode: mode, tilt: tilt)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if filmMode { s.showHint("电影效果：人物清晰、背景虚化") }
                else if didBlur { s.showHint("人像：已虚化背景") }
                let result = UIHostingController(rootView: AnalysisView(
                    image: finalImage, analysis: analysis,
                    onRetake: { [weak self] in self?.dismiss(animated: true) },
                    onSave: { [weak self] in
                        guard let s = self else { return }
                        UIImageWriteToSavedPhotosAlbum(finalImage, s, #selector(s.imageSaved(_:didFinishSavingWithError:contextInfo:)), nil)
                    },
                    onEdit: { [weak self] in
                        guard let s = self else { return }
                        let edit = UIHostingController(rootView: ProEditView(
                            source: finalImage, mode: mode,
                            onSave: { out in
                                UIImageWriteToSavedPhotosAlbum(out, s, #selector(s.imageSaved(_:didFinishSavingWithError:contextInfo:)), nil)
                            },
                            onCancel: { s.dismiss(animated: true) }
                        ))
                        edit.modalPresentationStyle = .fullScreen
                        s.present(edit, animated: true)
                    }
                ))
                result.modalPresentationStyle = .fullScreen
                s.present(result, animated: true)
            }
        }
    }
    @objc private func imageSaved(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        DispatchQueue.main.async { [weak self] in
            self?.dismiss(animated: true) { self?.showHint(error == nil ? "✓ 已保存到相册" : "没有相册权限，请在设置中允许") }
        }
    }

    // MARK: 自动更新（保留）
    private func checkUpdate() {
        UpdateChecker.shared.checkLatest { [weak self] info in
            guard let info = info else { return }
            DispatchQueue.main.async {
                guard let s = self else { return }
                let ac = UIAlertController(title: "发现新版本", message: "新版本 \(info.tag) 已发布，点「立即更新」跳转到巨魔安装。", preferredStyle: .alert)
                ac.addAction(UIAlertAction(title: "稍后", style: .cancel))
                ac.addAction(UIAlertAction(title: "立即更新", style: .default) { _ in UpdateChecker.shared.install(info) })
                s.present(ac, animated: true)
            }
        }
    }
}
