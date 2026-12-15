import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion
import CoreImage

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

/// 启动路由：正常直接进相机；上次崩过则进诊断页
struct AppRoot: View {
    @State private var showCamera = false
    @State private var booted = false

    var body: some View {
        Group {
            if showCamera {
                CameraView().ignoresSafeArea()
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
            } else {
                LaunchGuard.shared.markLaunching()
                showCamera = true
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
    func makeUIViewController(context: Context) -> CameraViewController { CameraViewController() }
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

    /// 中央小黄点（替代原准星圆圈，对齐用户要求）
    private func drawReticle(_ ctx: CGContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        ctx.saveGState()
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
}

// MARK: - 出片编辑页（比例 + 参数水印，保留）
enum OutputRatio: Int, CaseIterable {
    case original = 0, r3x4 = 1, r1x1 = 2, r9x16 = 3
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

    // ===== 原生相机 UI =====
    private let previewBox = UIView()          // 全屏取景
    private let overlayView = CompositionOverlayView()
    private let flashView = UIView()
    private let topTools = UIView()            // 顶部工具栏容器
    private let flashBtn = UIButton(type: .system)
    private let timerBtn = UIButton(type: .system)
    private let exposureLabel = UILabel()
    private let expandBtn = UIButton(type: .system)
    private let rawBtn = UIButton(type: .system)
    private let liveBtn = UIButton(type: .system)
    private var extraToolsVisible = false
    private let gridBtn = UIButton(type: .system)
    private let aiToggleBtn = UIButton(type: .system)
    private let levelBtn = UIButton(type: .system)

    private let zoomCapsule = UIView()         // .5 / 1x / 2 / 3
    private var zoomButtons: [UIButton] = []
    private var zoomIndex = 1                  // 默认 1x

    private let modeScrollView = UIScrollView()// 模式横滑
    private let modeStack = UIStackView()
    private var modeButtons: [UIButton] = []
    private let nativeModes = ["动作", "电影效果", "视频", "照片", "人像", "全景"]
    private var nativeModeIndex = 3            // 默认"照片"

    private let bottomBar = UIView()
    private let albumBtn = UIButton(type: .system)
    private let albumThumb = UIImageView()
    private let shutterButton = UIButton(type: .custom)
    private let flipBtn = UIButton(type: .system)

    private let aiBadge = UILabel()            // 顶部小标"AI构图 开"
    private let guideTextLabel = UILabel()     // 取景区持续引导文字
    private let hintLabel = UILabel()
    private var hintWork: DispatchWorkItem?

    private let yellow = UIColor(red: 1.0, green: 0.85, blue: 0.27, alpha: 1)

    // MARK: 生命周期
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        LaunchGuard.shared.installCrashHandler()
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

    // MARK: 原生相机界面
    private func setupUI() {
        // 全屏取景
        view.addSubview(previewBox)
        previewBox.backgroundColor = UIColor(white: 0.07, alpha: 1)
        previewBox.clipsToBounds = true
        overlayView.frame = previewBox.bounds
        previewBox.addSubview(overlayView)

        // 闪光白层
        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        // AI 小标（时间戳下方）
        aiBadge.text = "✦ AI构图"
        aiBadge.font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        aiBadge.textColor = .black
        aiBadge.backgroundColor = yellow
        aiBadge.textAlignment = .center
        aiBadge.layer.cornerRadius = 9
        aiBadge.clipsToBounds = true
        previewBox.addSubview(aiBadge)

        // 持续引导文字（取景区上方居中）
        guideTextLabel.text = "把主体放进取景区"
        guideTextLabel.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        guideTextLabel.textColor = .white
        guideTextLabel.textAlignment = .center
        guideTextLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        guideTextLabel.layer.cornerRadius = 13
        guideTextLabel.clipsToBounds = true
        previewBox.addSubview(guideTextLabel)

        // ===== 顶部工具栏 =====
        view.addSubview(topTools)
        topTools.backgroundColor = UIColor.black.withAlphaComponent(0.35)

        topIconBtn(flashBtn, symbol: "bolt.slash.fill")
        topBtnAction(flashBtn, #selector(toggleFlash))
        topTools.addSubview(flashBtn)

        topIconBtn(timerBtn, symbol: "timer")
        topBtnAction(timerBtn, #selector(toggleTimer))
        topTools.addSubview(timerBtn)

        exposureLabel.text = "0.0"
        exposureLabel.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        exposureLabel.textColor = yellow
        exposureLabel.textAlignment = .center
        let evTap = UITapGestureRecognizer(target: self, action: #selector(adjustExposure))
        exposureLabel.isUserInteractionEnabled = true
        exposureLabel.addGestureRecognizer(evTap)
        topTools.addSubview(exposureLabel)

        topIconBtn(expandBtn, symbol: "chevron.up")
        topBtnAction(expandBtn, #selector(toggleExtraTools))
        topTools.addSubview(expandBtn)

        rawBtn.setTitle("RAW", for: .normal)
        rawBtn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 12)
        rawBtn.tintColor = .white
        rawBtn.layer.cornerRadius = 15
        rawBtn.layer.borderWidth = 1.2
        rawBtn.layer.borderColor = UIColor.white.cgColor
        topBtnAction(rawBtn, #selector(toggleRAW))
        topTools.addSubview(rawBtn)

        topIconBtn(liveBtn, symbol: "circle.circle.fill")
        topBtnAction(liveBtn, #selector(toggleLive))
        topTools.addSubview(liveBtn)

        // 展开的额外工具（网格/AI/水平仪）
        topIconBtn(gridBtn, symbol: "grid")
        topBtnAction(gridBtn, #selector(toggleGrid))
        gridBtn.alpha = 0; topTools.addSubview(gridBtn)
        topIconBtn(aiToggleBtn, symbol: "sparkles")
        topBtnAction(aiToggleBtn, #selector(toggleAI))
        aiToggleBtn.alpha = 0; topTools.addSubview(aiToggleBtn)
        topIconBtn(levelBtn, symbol: "level")
        topBtnAction(levelBtn, #selector(toggleLevel))
        levelBtn.alpha = 0; topTools.addSubview(levelBtn)

        // ===== 变焦胶囊 .5 / 1x / 2 / 3 =====
        view.addSubview(zoomCapsule)
        zoomCapsule.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        zoomCapsule.layer.cornerRadius = 18
        for (i, z) in ["0.5", "1x", "2", "3"].enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(z, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            b.tag = i
            b.addTarget(self, action: #selector(tapZoom(_:)), for: .touchUpInside)
            zoomCapsule.addSubview(b)
            zoomButtons.append(b)
        }

        // ===== 模式横滑栏 =====
        view.addSubview(modeScrollView)
        modeScrollView.showsHorizontalScrollIndicator = false
        modeScrollView.backgroundColor = .clear
        modeStack.axis = .horizontal
        modeStack.spacing = 24
        modeStack.alignment = .center
        modeScrollView.addSubview(modeStack)
        for (i, name) in nativeModes.enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(name, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            b.tag = i
            b.addTarget(self, action: #selector(tapNativeMode(_:)), for: .touchUpInside)
            modeStack.addArrangedSubview(b)
            modeButtons.append(b)
        }

        // ===== 底部控制栏 =====
        view.addSubview(bottomBar)
        bottomBar.backgroundColor = UIColor.black.withAlphaComponent(0.28)

        albumBtn.backgroundColor = UIColor(white: 0.2, alpha: 1)
        albumBtn.layer.cornerRadius = 6
        albumBtn.clipsToBounds = true
        albumBtn.addSubview(albumThumb)
        albumThumb.contentMode = .scaleAspectFill
        albumThumb.clipsToBounds = true
        albumThumb.backgroundColor = UIColor(white: 0.25, alpha: 1)
        topBtnAction(albumBtn, #selector(openAlbum))
        bottomBar.addSubview(albumBtn)
        loadAlbumThumb()

        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 3
        shutterButton.layer.borderColor = UIColor.clear.cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        bottomBar.addSubview(shutterButton)

        topIconBtn(flipBtn, symbol: "arrow.triangle.2.circlepath.circle.fill")
        topBtnAction(flipBtn, #selector(flip))
        bottomBar.addSubview(flipBtn)

        // 提示气泡
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)

        // 所有参与约束的控件先入层级
        let all: [UIView] = [previewBox, overlayView, flashView, aiBadge, guideTextLabel, topTools,
                             flashBtn, timerBtn, exposureLabel, expandBtn, rawBtn, liveBtn,
                             gridBtn, aiToggleBtn, levelBtn, zoomCapsule, modeScrollView, modeStack,
                             bottomBar, albumBtn, albumThumb, shutterButton, flipBtn, hintLabel]
        all.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        let sa = view.safeAreaLayoutGuide
        var cs: [NSLayoutConstraint] = [
            // 取景铺满
            previewBox.topAnchor.constraint(equalTo: view.topAnchor),
            previewBox.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewBox.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // 顶部工具栏
            topTools.topAnchor.constraint(equalTo: sa.topAnchor, constant: 4),
            topTools.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topTools.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topTools.heightAnchor.constraint(equalToConstant: 44),

            // 变焦胶囊（模式栏上方）
            zoomCapsule.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            zoomCapsule.bottomAnchor.constraint(equalTo: modeScrollView.topAnchor, constant: -14),
            zoomCapsule.heightAnchor.constraint(equalToConstant: 36),
            zoomCapsule.widthAnchor.constraint(equalToConstant: 190),

            // 模式横滑
            modeScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            modeScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            modeScrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -6),
            modeScrollView.heightAnchor.constraint(equalToConstant: 34),
            modeStack.leadingAnchor.constraint(equalTo: modeScrollView.leadingAnchor, constant: 16),
            modeStack.trailingAnchor.constraint(equalTo: modeScrollView.trailingAnchor, constant: -16),
            modeStack.topAnchor.constraint(equalTo: modeScrollView.topAnchor),
            modeStack.bottomAnchor.constraint(equalTo: modeScrollView.bottomAnchor),

            // 底部控制栏
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: sa.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 96),

            // 中央快门
            shutterButton.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            shutterButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),

            // 相册 / 翻转
            albumBtn.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 22),
            albumBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            albumBtn.widthAnchor.constraint(equalToConstant: 46),
            albumBtn.heightAnchor.constraint(equalToConstant: 46),
            albumThumb.topAnchor.constraint(equalTo: albumBtn.topAnchor),
            albumThumb.leadingAnchor.constraint(equalTo: albumBtn.leadingAnchor),
            albumThumb.trailingAnchor.constraint(equalTo: albumBtn.trailingAnchor),
            albumThumb.bottomAnchor.constraint(equalTo: albumBtn.bottomAnchor),
            flipBtn.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -22),
            flipBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            flipBtn.widthAnchor.constraint(equalToConstant: 44),
            flipBtn.heightAnchor.constraint(equalToConstant: 44),

            // AI 小标
            aiBadge.topAnchor.constraint(equalTo: topTools.bottomAnchor, constant: 8),
            aiBadge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            aiBadge.widthAnchor.constraint(equalToConstant: 66),
            aiBadge.heightAnchor.constraint(equalToConstant: 18),

            // 持续引导文字（AI 小标右侧同一行）
            guideTextLabel.topAnchor.constraint(equalTo: topTools.bottomAnchor, constant: 6),
            guideTextLabel.leadingAnchor.constraint(equalTo: aiBadge.trailingAnchor, constant: 8),
            guideTextLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            guideTextLabel.heightAnchor.constraint(equalToConstant: 28),

            // 提示
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: modeScrollView.topAnchor, constant: -70)
        ]
        // 顶部 6 按钮等分布局
        let topRow: [UIView] = [flashBtn, timerBtn, exposureLabel, expandBtn, rawBtn, liveBtn]
        for (i, b) in topRow.enumerated() {
            cs.append(b.centerYAnchor.constraint(equalTo: topTools.centerYAnchor))
            if i == 0 {
                cs.append(b.leadingAnchor.constraint(equalTo: topTools.leadingAnchor, constant: 16))
                cs.append(b.widthAnchor.constraint(equalToConstant: 34))
            } else if b === exposureLabel {
                cs.append(b.widthAnchor.constraint(equalToConstant: 40))
                cs.append(b.leadingAnchor.constraint(equalTo: timerBtn.trailingAnchor, constant: 6))
            } else if b === expandBtn {
                cs.append(b.centerXAnchor.constraint(equalTo: topTools.centerXAnchor))
                cs.append(b.widthAnchor.constraint(equalToConstant: 34))
            } else if b === rawBtn {
                cs.append(b.widthAnchor.constraint(equalToConstant: 46))
                cs.append(b.trailingAnchor.constraint(equalTo: liveBtn.leadingAnchor, constant: -12))
            } else if b === liveBtn {
                cs.append(b.widthAnchor.constraint(equalToConstant: 34))
                cs.append(b.trailingAnchor.constraint(equalTo: topTools.trailingAnchor, constant: -16))
            } else {
                cs.append(b.widthAnchor.constraint(equalToConstant: 34))
                cs.append(b.leadingAnchor.constraint(equalTo: flashBtn.trailingAnchor, constant: 8))
            }
            cs.append(b.heightAnchor.constraint(equalToConstant: 34))
        }
        // 展开工具：藏在 expandBtn 下方一排
        let extraRow: [UIView] = [gridBtn, aiToggleBtn, levelBtn]
        for (i, b) in extraRow.enumerated() {
            cs.append(b.topAnchor.constraint(equalTo: topTools.bottomAnchor, constant: 6))
            cs.append(b.widthAnchor.constraint(equalToConstant: 36))
            cs.append(b.heightAnchor.constraint(equalToConstant: 36))
            cs.append(b.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16 + CGFloat(i) * 44))
        }
        // 变焦 4 等分
        for (i, b) in zoomButtons.enumerated() {
            cs.append(b.topAnchor.constraint(equalTo: zoomCapsule.topAnchor))
            cs.append(b.bottomAnchor.constraint(equalTo: zoomCapsule.bottomAnchor))
            cs.append(b.widthAnchor.constraint(equalToConstant: 44))
            cs.append(b.leadingAnchor.constraint(equalTo: zoomCapsule.leadingAnchor, constant: 3 + CGFloat(i) * 46))
        }
        NSLayoutConstraint.activate(cs)
        refreshAll()
    }

    // MARK: 工具按钮样式
    private func topIconBtn(_ b: UIButton, symbol: String) {
        if #available(iOS 13.0, *) {
            b.setImage(UIImage(systemName: symbol), for: .normal)
        }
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
        // 原生模式高亮（选中黄）
        for (i, b) in modeButtons.enumerated() {
            let on = i == nativeModeIndex
            b.setTitleColor(on ? yellow : UIColor.white.withAlphaComponent(0.65), for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: on ? 16 : 15, weight: on ? .bold : .medium)
        }
        // 变焦高亮
        for (i, b) in zoomButtons.enumerated() {
            b.setTitleColor(i == zoomIndex ? yellow : UIColor.white.withAlphaComponent(0.7), for: .normal)
        }
        // AI 状态
        overlayView.aiOn = aiActive
        aiBadge.text = aiActive ? "✦ AI构图" : "AI 已关"
        aiBadge.backgroundColor = aiActive ? yellow : UIColor.gray
        aiToggleBtn.alpha = extraToolsVisible ? (aiActive ? 1 : 0.5) : 0
        gridBtn.alpha = extraToolsVisible ? (overlayView.showGrid ? 1 : 0.5) : 0
        levelBtn.alpha = extraToolsVisible ? 1 : 0
        // 定时器图标
        if #available(iOS 13.0, *) {
            timerBtn.setImage(UIImage(systemName: timerSeconds == 0 ? "timer" : "timer.circle.fill"), for: .normal)
        }
        // RAW / Live 选中高亮（开=黄底黑字，关=黑底白字）
        rawBtn.backgroundColor = rawOn ? yellow : UIColor.black.withAlphaComponent(0.35)
        rawBtn.tintColor = rawOn ? .black : .white
        liveBtn.backgroundColor = liveOn ? yellow : UIColor.black.withAlphaComponent(0.35)
        liveBtn.tintColor = liveOn ? .black : .white
        if #available(iOS 13.0, *) {
            liveBtn.setImage(UIImage(systemName: liveOn ? "circle.circle.fill" : "circle.circle"), for: .normal)
        }
        // AI 模式跟随原生模式：人像→portrait 全景→scene 其它→object
        switch nativeModeIndex {
        case 4: sceneMode = .portrait
        case 5: sceneMode = .scene
        default: sceneMode = .object
        }
        // 录制状态：快门变红圆角方块、AI 标变红
        if nativeModeIndex == 2 {
            shutterButton.backgroundColor = isRecording ? UIColor(red: 1.0, green: 0.25, blue: 0.25, alpha: 1) : .white
            shutterButton.layer.cornerRadius = isRecording ? 10 : (shutterButton.bounds.width / 2)
            aiBadge.text = isRecording ? "● REC" : "视频模式"
            aiBadge.backgroundColor = isRecording ? UIColor(red: 1.0, green: 0.25, blue: 0.25, alpha: 1) : yellow
        } else {
            shutterButton.backgroundColor = .white
            shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
        }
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
                self?.exposureLabel.text = ev
                self?.applyExposure(Float(ev) ?? 0)
            })
        }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        ac.popoverPresentationController?.sourceView = exposureLabel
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
        extraToolsVisible = !extraToolsVisible
        refreshAll()
        showHint(extraToolsVisible ? "更多工具：网格 / AI / 水平仪" : "工具已收起")
    }
    @objc private func toggleGrid() {
        overlayView.showGrid = !overlayView.showGrid
        overlayView.setNeedsDisplay()
        refreshAll()
        showHint(overlayView.showGrid ? "九宫格已开" : "九宫格已关")
    }
    @objc private func toggleLevel() { showHint("水平仪：拍后分析会给出摆平建议") }
    @objc private func toggleAI() {
        aiActive = !aiActive
        if !aiActive { overlayView.result = GuideResult() }
        refreshAll()
        showHint(aiActive ? "AI 构图已开" : "AI 构图已关")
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
                onSave: { self?.dismiss(animated: true) }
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
        if frameCounter % 3 != 0 { return }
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

    private func makeResult(subject: CGPoint, hasSubject: Bool, extraGood: Bool, box: CGRect = .zero) -> GuideResult {
        var r = GuideResult()
        r.hasSubject = hasSubject
        r.subject = subject
        r.subjectBox = box
        return r
    }

    /// 各模式的固定推荐构图框（归一化）。人像→左三分点竖框；风景→下三分之一横线带；物品→居中方框
    private func targetBoxFor(_ mode: SceneMode) -> CGRect {
        switch mode {
        case .portrait:
            // 主体放在左三分点，竖构图（眼睛略高于上三分线）
            return CGRect(x: 0.10, y: 0.12, width: 0.30, height: 0.62)
        case .scene:
            // 风景：地平线落在下三分之一，推荐一个横向区域
            return CGRect(x: 0.08, y: 0.52, width: 0.84, height: 0.18)
        case .object:
            // 物品：居中方框
            return CGRect(x: 0.30, y: 0.28, width: 0.40, height: 0.44)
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
        // 平滑：α=0.25，主体框/中心稳定不飘
        let a: CGFloat = 0.25
        if r.hasSubject {
            if !smoothInit {
                smoothCenter = r.subject
                if r.subjectBox != .zero { smoothBox = r.subjectBox }
                smoothInit = true
            } else {
                smoothCenter = CGPoint(x: smoothCenter.x + (r.subject.x - smoothCenter.x) * a,
                                       y: smoothCenter.y + (r.subject.y - smoothCenter.y) * a)
                if r.subjectBox != .zero {
                    smoothBox = CGRect(x: smoothBox.minX + (r.subjectBox.minX - smoothBox.minX) * a,
                                       y: smoothBox.minY + (r.subjectBox.minY - smoothBox.minY) * a,
                                       width: smoothBox.width + (r.subjectBox.width - smoothBox.width) * a,
                                       height: smoothBox.height + (r.subjectBox.height - smoothBox.height) * a)
                }
            }
            out.subject = smoothCenter
            if r.subjectBox != .zero { out.subjectBox = smoothBox }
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
            let inX = abs(dx) < tb.width * 0.5
            let inY = abs(dy) < tb.height * 0.5
            let area = out.subjectBox.width * out.subjectBox.height
            let who = sceneMode == .portrait ? "人" : "物品"
            if inX && inY && area >= 0.04 && area <= 0.55 {
                out.ready = true
                out.advice = "✓ 位置很好，可以拍了"
            } else if abs(dx) > tb.width * 0.5 {
                out.advice = dx > 0 ? "往左移手机，让\(who)靠左" : "往右移手机，让\(who)靠右"
            } else if dy > tb.height * 0.5 {
                out.advice = "把手机抬高一点"
            } else if dy < -tb.height * 0.5 {
                out.advice = "把手机放低一点"
            } else if area < 0.04 {
                out.advice = "离近一点，\(who)太小"
            } else {
                out.advice = "退后一点，\(who)太满"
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
        guideTextLabel.textColor = ready ? yellow : .white
        guideTextLabel.backgroundColor = ready ? UIColor.black.withAlphaComponent(0.75) : UIColor.black.withAlphaComponent(0.5)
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
        publish(r)
    }
    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let s = self, let motion = m else { return }
            let g = motion.gravity
            s.deviceTilt = CGFloat(atan2(Double(g.x), Double(-g.y)) * 180.0 / Double.pi)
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
