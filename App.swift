import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion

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
    var ready = false
    var subject: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var hasSubject = false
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
    var showGrid = false
    var result = GuideResult()

    private let amber = UIColor.white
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

        // 三分线（开关控制）
        if showGrid { drawGrid(ctx, r) }

        // 人像骨架
        if !result.poseJoints.isEmpty { drawSkeleton(ctx, result.poseJoints, r) }

        // 中央准星
        drawReticle(ctx, r)

        // 主体目标圈（白虚线 → 到位绿色实线+勾）
        if result.hasSubject {
            let center = viewPoint(result.subject)
            let radius = max(30, min(52, r.width * 0.085))
            drawTargetRing(ctx, center, ready: result.ready, radius: radius)
        }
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

    /// 中央固定准星：四段短线 + 中心白点（对齐炅图）
    private func drawReticle(_ ctx: CGContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2); ctx.setLineCap(.round)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: c.x - 20, y: c.y)); p.addLine(to: CGPoint(x: c.x - 7, y: c.y))
        p.move(to: CGPoint(x: c.x + 7, y: c.y)); p.addLine(to: CGPoint(x: c.x + 20, y: c.y))
        p.move(to: CGPoint(x: c.x, y: c.y - 20)); p.addLine(to: CGPoint(x: c.x, y: c.y - 7))
        p.move(to: CGPoint(x: c.x, y: c.y + 7)); p.addLine(to: CGPoint(x: c.x, y: c.y + 20))
        ctx.addPath(p.cgPath); ctx.strokePath()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5))
        ctx.restoreGState()
    }

    /// 主体目标圈：白色虚线圈 + 中心十字；到位变绿实线
    private func drawTargetRing(_ ctx: CGContext, _ center: CGPoint, ready: Bool, radius: CGFloat) {
        ctx.saveGState()
        let color = ready ? greenC : amber
        ctx.setLineWidth(ready ? 3 : 2)
        ctx.setStrokeColor(color.withAlphaComponent(ready ? 1 : 0.9).cgColor)
        ctx.setLineDash(phase: 0, lengths: ready ? [] : [7, 6])
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(1.5)
        let k = radius * 0.35
        let p = UIBezierPath()
        p.move(to: CGPoint(x: center.x - k, y: center.y)); p.addLine(to: CGPoint(x: center.x + k, y: center.y))
        p.move(to: CGPoint(x: center.x, y: center.y - k)); p.addLine(to: CGPoint(x: center.x, y: center.y + k))
        ctx.addPath(p.cgPath); ctx.strokePath()
        if ready {
            let cx = center.x + radius * 0.8, cy = center.y - radius * 0.8
            ctx.setLineWidth(3); ctx.setStrokeColor(greenC.cgColor)
            let q = UIBezierPath()
            q.move(to: CGPoint(x: cx - 8, y: cy))
            q.addLine(to: CGPoint(x: cx - 2, y: cy + 6))
            q.addLine(to: CGPoint(x: cx + 9, y: cy - 7))
            ctx.addPath(q.cgPath); ctx.strokePath()
        }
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

// MARK: - 相机控制器（炅图式界面）
final class CameraViewController: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.h.goutu.session")
    private let videoQueue = DispatchQueue(label: "com.h.goutu.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private lazy var motionManager = CMMotionManager()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var isCapturing = false
    private var frameCounter = 0
    private var stableTimer: Timer?
    private var countdownTimer: Timer?
    private var countdownLeft = 0

    private var isFront = true
    private var sceneMode: SceneMode = .portrait
    private var aiActive = true
    private var deviceTilt: CGFloat = 0
    private var timerSeconds = 0       // 0=关 / 3 / 10
    private var filterIndex = 0        // 0=原图 1=暖 2=冷

    // 界面容器
    private let navBar = UIView()
    private let navTitle = UILabel()
    private let backBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private let radBtn = UIButton(type: .system)
    private let flashTopBtn = UIButton(type: .system)
    private let timerTopBtn = UIButton(type: .system)
    private let settingTopBtn = UIButton(type: .system)

    private let frameBox = UIView()          // 取景区（圆角）
    private let overlayView = CompositionOverlayView()
    private let flashView = UIView()
    private let tutorialCard = UIView()
    private let stepLabel = UILabel()
    private let descLabel = UILabel()
    private let simLabel = UILabel()

    private let toolRow = UIView()
    private var toolButtons: [UIButton] = []
    private let tabRow = UIView()
    private var tabButtons: [UIButton] = []

    private let leftBtn = UIButton(type: .system)     // ✦
    private let shutterButton = UIButton(type: .custom)
    private let aiBigButton = UIButton(type: .system) // 粉色「人像构图」
    private let hintLabel = UILabel()
    private var hintWork: DispatchWorkItem?

    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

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
        // 稳定后清除"启动中"标记：正常启动不会进诊断页
        stableTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            LaunchGuard.shared.markStable()
            self?.checkUpdate()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = frameBox.bounds
        overlayView.frame = frameBox.bounds
        frameBox.layer.cornerRadius = 14
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        stableTimer?.invalidate()
        countdownTimer?.invalidate()
        if motionManager.isDeviceMotionActive { motionManager.stopDeviceMotionUpdates() }
    }

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        frameBox.layer.insertSublayer(previewLayer, at: 0)
    }

    // MARK: 界面（严格按炅图截图布局）
    private func setupUI() {
        // 取景区
        view.addSubview(frameBox)
        frameBox.backgroundColor = UIColor(white: 0.08, alpha: 1)
        frameBox.clipsToBounds = true
        overlayView.frame = frameBox.bounds
        frameBox.addSubview(overlayView)

        // 闪光层
        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        // 教程卡（叠在取景区内顶部）
        tutorialCard.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        tutorialCard.layer.cornerRadius = 10
        frameBox.addSubview(tutorialCard)

        stepLabel.font = UIFont.boldSystemFont(ofSize: 15)
        stepLabel.textColor = .white
        stepLabel.textAlignment = .center
        tutorialCard.addSubview(stepLabel)

        descLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .medium)
        descLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        descLabel.textAlignment = .center
        descLabel.numberOfLines = 2
        tutorialCard.addSubview(descLabel)

        simLabel.text = "模拟画面 · 去 App 实拍"
        simLabel.font = UIFont.systemFont(ofSize: 10)
        simLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        simLabel.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        simLabel.textAlignment = .center
        simLabel.layer.cornerRadius = 8
        simLabel.clipsToBounds = true
        frameBox.addSubview(simLabel)

        // 顶部取景区内三个圆按钮
        roundBtn(flashTopBtn, symbol: "bolt.slash.fill")
        roundBtn(timerTopBtn, symbol: "timer")
        roundBtn(settingTopBtn, symbol: "gearshape.fill")
        frameBox.addSubview(flashTopBtn)
        frameBox.addSubview(timerTopBtn)
        frameBox.addSubview(settingTopBtn)
        flashTopBtn.addTarget(self, action: #selector(toggleFlash), for: .touchUpInside)
        timerTopBtn.addTarget(self, action: #selector(toggleTimer), for: .touchUpInside)
        settingTopBtn.addTarget(self, action: #selector(toggleGrid), for: .touchUpInside)

        // 顶部导航栏
        view.addSubview(navBar)
        navBar.backgroundColor = .clear
        navTitle.text = "人像模式教程"
        navTitle.textColor = .white
        navTitle.font = UIFont.boldSystemFont(ofSize: 16)
        navTitle.textAlignment = .center
        navBar.addSubview(navTitle)
        backBtn.setTitle("‹", for: .normal)
        backBtn.titleLabel?.font = UIFont.systemFont(ofSize: 30, weight: .light)
        backBtn.tintColor = .white
        navBar.addSubview(backBtn)
        moreBtn.setTitle("•••", for: .normal)
        moreBtn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 15)
        moreBtn.tintColor = .white
        navBar.addSubview(moreBtn)
        radBtn.setTitle("◉", for: .normal)
        radBtn.titleLabel?.font = UIFont.systemFont(ofSize: 18)
        radBtn.tintColor = .white
        navBar.addSubview(radBtn)

        // 工具栏：选择主体 / 调色盘 / 3:4 / 翻转
        view.addSubview(toolRow)
        let toolItems: [(String, String, Selector)] = [
            ("viewfinder", "选择主体", #selector(toolSubject)),
            ("sparkles", "调色盘", #selector(toolFilter)),
            ("rectangle.on.rectangle", "3:4", #selector(toolRatio)),
            ("arrow.triangle.2.circlepath", "翻转", #selector(flip))
        ]
        for item in toolItems {
            let b = makeToolButton(symbol: item.0, title: titleForToolSymbol(item.0))
            b.addTarget(self, action: item.2, for: .touchUpInside)
            toolRow.addSubview(b)
            toolButtons.append(b)
        }

        // 模式 tab：人像 / 风景 / 物品
        view.addSubview(tabRow)
        for (i, name) in ["人像", "风景", "物品"].enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(name, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
            b.tag = i
            b.addTarget(self, action: #selector(tapMode(_:)), for: .touchUpInside)
            tabRow.addSubview(b)
            tabButtons.append(b)
        }

        // 底部三控件
        leftBtn.setTitle("✦", for: .normal)
        leftBtn.titleLabel?.font = UIFont.systemFont(ofSize: 24)
        view.addSubview(leftBtn)

        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 3
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        view.addSubview(shutterButton)

        aiBigButton.setTitle("人像\n构图", for: .normal)
        aiBigButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13)
        aiBigButton.titleLabel?.numberOfLines = 2
        aiBigButton.titleLabel?.textAlignment = .center
        aiBigButton.addTarget(self, action: #selector(toggleAI), for: .touchUpInside)
        view.addSubview(aiBigButton)

        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)

        // 关键：所有参与约束的控件必须先入视图层级（否则"无共同祖先"崩溃）
        let all: [UIView] = [frameBox, navBar, navTitle, backBtn, moreBtn, radBtn,
                             tutorialCard, stepLabel, descLabel, simLabel,
                             flashTopBtn, timerTopBtn, settingTopBtn,
                             toolRow, tabRow, leftBtn, shutterButton, aiBigButton, hintLabel]
        all.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        let sa = view.safeAreaLayoutGuide
        var cs: [NSLayoutConstraint] = [
            // 导航栏
            navBar.topAnchor.constraint(equalTo: sa.topAnchor, constant: 2),
            navBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            navBar.heightAnchor.constraint(equalToConstant: 40),
            backBtn.leadingAnchor.constraint(equalTo: navBar.leadingAnchor, constant: 12),
            backBtn.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            backBtn.widthAnchor.constraint(equalToConstant: 32),
            navTitle.centerXAnchor.constraint(equalTo: navBar.centerXAnchor),
            navTitle.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            moreBtn.trailingAnchor.constraint(equalTo: radBtn.leadingAnchor, constant: -14),
            moreBtn.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            radBtn.trailingAnchor.constraint(equalTo: navBar.trailingAnchor, constant: -14),
            radBtn.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),

            // 取景区（上下弹性，适配各种屏）
            frameBox.topAnchor.constraint(equalTo: navBar.bottomAnchor, constant: 6),
            frameBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            frameBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            frameBox.bottomAnchor.constraint(equalTo: toolRow.topAnchor, constant: -10),

            // 教程卡（取景区内顶部，避开三个圆按钮）
            tutorialCard.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 62),
            tutorialCard.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 18),
            tutorialCard.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -18),
            stepLabel.topAnchor.constraint(equalTo: tutorialCard.topAnchor, constant: 10),
            stepLabel.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 10),
            stepLabel.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -10),
            descLabel.topAnchor.constraint(equalTo: stepLabel.bottomAnchor, constant: 4),
            descLabel.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 10),
            descLabel.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -10),
            descLabel.bottomAnchor.constraint(equalTo: tutorialCard.bottomAnchor, constant: -10),
            simLabel.bottomAnchor.constraint(equalTo: frameBox.bottomAnchor, constant: -10),
            simLabel.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -10),

            // 取景区内三个圆按钮
            flashTopBtn.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 10),
            flashTopBtn.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 10),
            flashTopBtn.widthAnchor.constraint(equalToConstant: 38),
            flashTopBtn.heightAnchor.constraint(equalToConstant: 38),
            timerTopBtn.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 10),
            timerTopBtn.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 56),
            timerTopBtn.widthAnchor.constraint(equalToConstant: 38),
            timerTopBtn.heightAnchor.constraint(equalToConstant: 38),
            settingTopBtn.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 10),
            settingTopBtn.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -10),
            settingTopBtn.widthAnchor.constraint(equalToConstant: 38),
            settingTopBtn.heightAnchor.constraint(equalToConstant: 38),

            // 模式 tab：锚定到底部快门上方，给整条垂直链一个确定的底部端点
            tabRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabRow.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -8),
            tabRow.heightAnchor.constraint(equalToConstant: 30),
            // 工具栏：锚定到 tab 上方
            toolRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            toolRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            toolRow.bottomAnchor.constraint(equalTo: tabRow.topAnchor, constant: -4),
            toolRow.heightAnchor.constraint(equalToConstant: 56),

            // 底部三控件
            leftBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 26),
            leftBtn.bottomAnchor.constraint(equalTo: sa.bottomAnchor, constant: -18),
            leftBtn.widthAnchor.constraint(equalToConstant: 56),
            leftBtn.heightAnchor.constraint(equalToConstant: 56),
            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: sa.bottomAnchor, constant: -16),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),
            aiBigButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -26),
            aiBigButton.bottomAnchor.constraint(equalTo: sa.bottomAnchor, constant: -18),
            aiBigButton.widthAnchor.constraint(equalToConstant: 58),
            aiBigButton.heightAnchor.constraint(equalToConstant: 58),

            // 提示气泡
            hintLabel.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -18),
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ]
        // 工具栏四等分
        for (i, b) in toolButtons.enumerated() {
            cs.append(b.topAnchor.constraint(equalTo: toolRow.topAnchor))
            cs.append(b.bottomAnchor.constraint(equalTo: toolRow.bottomAnchor))
            cs.append(b.widthAnchor.constraint(equalToConstant: 78))
            if i == 0 {
                cs.append(b.leadingAnchor.constraint(equalTo: toolRow.leadingAnchor))
            } else {
                cs.append(b.leadingAnchor.constraint(equalTo: toolButtons[i-1].trailingAnchor, constant: 8))
            }
        }
        // tab 三等分
        for (i, b) in tabButtons.enumerated() {
            cs.append(b.topAnchor.constraint(equalTo: tabRow.topAnchor))
            cs.append(b.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor))
            cs.append(b.widthAnchor.constraint(equalToConstant: 70))
            let c = b.centerXAnchor.constraint(equalTo: tabRow.centerXAnchor, constant: CGFloat(i - 1) * 78)
            cs.append(c)
        }
        NSLayoutConstraint.activate(cs)

        // 样式
        styleLeftButton()
        styleAIBigButton()
        refreshAll()
    }

    private func titleForToolSymbol(_ s: String) -> String {
        switch s {
        case "viewfinder": return "选择主体"
        case "sparkles": return "调色盘"
        case "rectangle.on.rectangle": return "3:4"
        default: return "翻转"
        }
    }

    private func makeToolButton(symbol: String, title: String) -> UIButton {
        let b = UIButton(type: .system)
        if #available(iOS 13.0, *) {
            let img = UIImage(systemName: symbol)
            b.setImage(img, for: .normal)
            b.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 20, weight: .regular), forImageIn: .normal)
        }
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = UIFont.systemFont(ofSize: 10)
        b.tintColor = .white
        b.setTitleColor(.white, for: .normal)
        b.imageView?.contentMode = .scaleAspectFit
        b.titleEdgeInsets = UIEdgeInsets(top: 24, left: -20, bottom: 0, right: 0)
        b.imageEdgeInsets = UIEdgeInsets(top: -8, left: 10, bottom: 8, right: -10)
        return b
    }

    private func roundBtn(_ b: UIButton, symbol: String) {
        if #available(iOS 13.0, *) {
            b.setImage(UIImage(systemName: symbol), for: .normal)
        }
        b.tintColor = .white
        b.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        b.layer.cornerRadius = 19
        b.clipsToBounds = true
    }

    private func styleLeftButton() {
        leftBtn.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        leftBtn.tintColor = .white
        leftBtn.layer.cornerRadius = 12
        leftBtn.clipsToBounds = true
    }
    private func styleAIBigButton() {
        aiBigButton.backgroundColor = pink
        aiBigButton.tintColor = .black
        aiBigButton.layer.cornerRadius = 12
        aiBigButton.clipsToBounds = true
    }

    private func refreshAll() {
        // 模式标题 + tab 高亮
        let titles = ["人像模式教程", "风景模式教程", "物品模式教程"]
        navTitle.text = titles[sceneMode.rawValue]
        for (i, b) in tabButtons.enumerated() {
            b.setTitleColor(i == sceneMode.rawValue ? pink : UIColor.white.withAlphaComponent(0.55), for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: i == sceneMode.rawValue ? .bold : .medium)
        }
        // AI 按钮状态
        aiBigButton.alpha = aiActive ? 1 : 0.5
        leftBtn.alpha = aiActive ? 1 : 0.5
        overlayView.aiOn = aiActive
        // 定时器图标
        if #available(iOS 13.0, *) {
            timerTopBtn.setImage(UIImage(systemName: timerSeconds == 0 ? "timer" : "timer.circle.fill"), for: .normal)
        }
        refreshTutorial()
        overlayView.setNeedsDisplay()
    }

    private func refreshTutorial() {
        if !aiActive {
            stepLabel.text = "构图引导已关闭"
            descLabel.text = "点右下「人像构图」开启对准引导"
            return
        }
        switch sceneMode {
        case .portrait:
            stepLabel.text = "移动画面对准人物 3/4"
            descLabel.text = "让中央准星进入人物圆圈，拍完自动分析构图"
        case .scene:
            stepLabel.text = "摆平手机对齐地平线 2/4"
            descLabel.text = "转动手机保持水平，拍完自动分析构图"
        case .object:
            stepLabel.text = "移动画面对准物品 2/4"
            descLabel.text = "让中央准星进入物品圆圈，拍完自动分析构图"
        }
        stepLabel.textColor = .white
    }

    // MARK: 交互
    @objc private func toggleAI() {
        aiActive = !aiActive
        if !aiActive { overlayView.result = GuideResult() }
        refreshAll()
    }
    @objc private func toolSubject() { toggleAI() }
    @objc private func toggleGrid() {
        overlayView.showGrid = !overlayView.showGrid
        overlayView.setNeedsDisplay()
        showHint(overlayView.showGrid ? "三分线已开" : "三分线已关")
    }
    @objc private func toggleTimer() {
        timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
        refreshAll()
        showHint(timerSeconds == 0 ? "定时关闭" : "定时 \(timerSeconds) 秒")
    }
    @objc private func toggleFlash() {
        // 手电筒仅后摄像头可靠；前置无闪光灯，只提示不设 AVCaptureDevice.torch，避免崩
        if isFront {
            showHint("前置摄像头无闪光灯")
        } else {
            guard let dev = currentInput?.device, dev.hasTorch else { showHint("此设备无闪光灯"); return }
            do {
                try dev.lockForConfiguration(); dev.torchMode = dev.torchMode == .on ? .off : .on; dev.unlockForConfiguration()
                showHint(dev.torchMode == .on ? "闪光灯已开" : "闪光灯已关")
            } catch { showHint("闪光灯不可用") }
        }
    }
    @objc private func toolFilter() {
        filterIndex = (filterIndex + 1) % 3
        showHint(["原图", "暖色调", "冷色调"][filterIndex])
    }
    @objc private func toolRatio() { showHint("出片可选 3:4 / 1:1 / 9:16") }
    @objc private func tapMode(_ sender: UIButton) {
        guard let m = SceneMode(rawValue: sender.tag) else { return }
        sceneMode = m
        overlayView.result = GuideResult()
        refreshAll()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    // MARK: 相机配置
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

    // MARK: 逐帧检测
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

    private func publish(_ r: GuideResult) {
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.overlayView.result = r
            s.overlayView.setNeedsDisplay()
            if r.ready {
                s.stepLabel.text = "✓ 到位，可以拍 4/4"
                s.stepLabel.textColor = s.view.tintColor
                s.descLabel.text = "准星已进圈，保持住按快门"
            } else {
                s.refreshTutorial()
            }
        }
    }

    /// 准星进圈判定：主体点与画面中心的距离
    private func makeResult(subject: CGPoint, hasSubject: Bool, extraGood: Bool) -> GuideResult {
        var r = GuideResult()
        r.hasSubject = hasSubject
        r.subject = subject
        guard hasSubject else {
            r.title = "找到主体"; return r
        }
        let dx = subject.x - 0.5, dy = subject.y - 0.5
        let inRing = sqrt(dx*dx + dy*dy) < 0.10
        if inRing && extraGood { r.ready = true }
        return r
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
        publish(makeResult(subject: center, hasSubject: true, extraGood: area > 0.08 && area < 0.7))
    }

    private func detectPortrait(_ sb: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        let bodyReq = VNDetectHumanBodyPoseRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([bodyReq, faceReq, saliencyReq])

        // 优先人体姿态（半身以上可用 nose+肩即可，不强求髋部）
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
                // 目标点取鼻/肩水平中点，构图更自然
                let lx = pt(.leftShoulder), rx = pt(.rightShoulder)
                let center = (lx != nil && rx != nil)
                    ? CGPoint(x: (lx!.x + rx!.x)/2, y: a.y)
                    : a
                var r = makeResult(subject: center, hasSubject: true, extraGood: true)
                r.poseJoints = joints
                publish(r); return
            }
        }
        // 兜底2：人脸框
        if let face = (faceReq.results as? [VNFaceObservation])?.first {
            let b = face.boundingBox
            let c = CGPoint(x: b.midX, y: 1 - b.midY)
            publish(makeResult(subject: c, hasSubject: true, extraGood: b.width * b.height > 0.02))
            return
        }
        // 兜底3：显著性主体；都没有才显示"未找到"
        if let sal = saliencyReq.results?.first as? VNSaliencyImageObservation,
           let obj = sal.salientObjects?.first {
            let b = obj.boundingBox
            let c = CGPoint(x: b.midX, y: 1 - b.midY)
            publish(makeResult(subject: c, hasSubject: true, extraGood: false))
            return
        }
        publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
    }

    private func detectScene() {
        let flat = abs(deviceTilt) <= 3
        var r = GuideResult()
        r.hasSubject = true
        r.subject = CGPoint(x: 0.5, y: 1.0/3)
        r.tilt = deviceTilt
        r.ready = flat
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

    // MARK: 拍照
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
        // 后台做 Vision 静态分析，主线程弹出结果页
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let analysis = CompositionAnalyzer.shared.analyze(image, mode: mode, tilt: tilt)
            DispatchQueue.main.async {
                guard let s = self else { return }
                let result = UIHostingController(rootView: AnalysisView(
                    image: image,
                    analysis: analysis,
                    onRetake: { [weak self] in self?.dismiss(animated: true) },
                    onSave: { [weak self] in
                        guard let s = self else { return }
                        // 保存原图到相册，随后进比例/水印出片页
                        UIImageWriteToSavedPhotosAlbum(image, s, #selector(s.imageSaved(_:didFinishSavingWithError:contextInfo:)), nil)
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

    // MARK: 自动更新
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
