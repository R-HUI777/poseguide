import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion

// MARK: - 崩溃探针：只在点「打开相机」时安装，绝不在 App 启动时碰，避免干扰启动
final class CrashProbe {
    static let shared = CrashProbe()
    private let key = "poseguide.crash.probe.v1"
    private var installed = false

    func install() {
        guard !installed else { return }
        installed = true
        NSSetUncaughtExceptionHandler { ex in
            let reason = ex.reason ?? "未知异常"
            let stack = ex.callStackSymbols.prefix(8).joined(separator: "\n")
            let defs = UserDefaults.standard
            defs.set("\(reason)\n\(stack)", forKey: "poseguide.crash.probe.v1")
            defs.synchronize()
        }
    }

    func consume() -> String? {
        let defs = UserDefaults.standard
        let s = defs.string(forKey: key)
        defs.removeObject(forKey: key)
        defs.synchronize()
        return s
    }
}

// MARK: - 自动更新：查 GitHub Releases 最新版本，发现新版弹提示，点一下调巨魔安装
/// 配置区：仓库地址 + 当前版本。每次发新版，改这里两个值即可。
private let UPDATE_REPO = "R-HUI777/poseguide"   // GitHub 仓库 owner/repo
private let APP_VERSION = 9                       // 当前版本号（对应 Release tag 的数字，如 v10）

struct UpdateInfo {
    let version: Int
    let tag: String
    let ipaURL: String
    let notes: String
}

final class UpdateChecker {
    static let shared = UpdateChecker()

    /// 查 GitHub 最新 Release。任何失败都静默返回 nil，绝不影响 App 使用。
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
                  let tag = json["tag_name"] as? String else {
                completion(nil); return
            }
            // 从 tag 里解析数字（支持 v10 / 10 / build10）
            let digits = tag.filter { $0.isNumber }
            guard let remote = Int(digits), remote > APP_VERSION else {
                completion(nil); return
            }
            // 找 .ipa 附件
            let assets = json["assets"] as? [[String: Any]] ?? []
            var ipaURL: String? = nil
            for a in assets {
                if let name = a["name"] as? String, name.lowercased().hasSuffix(".ipa"),
                   let dl = a["browser_download_url"] as? String {
                    ipaURL = dl; break
                }
            }
            guard let ipa = ipaURL else { completion(nil); return }
            let notes = json["body"] as? String ?? ""
            completion(UpdateInfo(version: remote, tag: tag, ipaURL: ipa, notes: notes))
        }.resume()
    }

    /// 调用巨魔从直链安装。url 参数做百分号编码。
    func install(_ info: UpdateInfo) {
        guard let encoded = info.ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "apple-magnifier://install?url=\(encoded)") else { return }
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { _ in }
        }
    }
}

// MARK: - App 入口（干净启动，与旧版一致：不在 init 里做任何自定义操作）

@main
struct PoseGuideApp: App {
    var body: some Scene {
        WindowGroup {
            DiagnosticView()
        }
    }
}

/// 诊断首页：纯 SwiftUI，只验证 App 能否启动；点按钮才进相机
struct DiagnosticView: View {
    @State private var showCamera = false
    @State private var crashText: String? = nil
    @State private var updateInfo: UpdateInfo? = nil

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.09).ignoresSafeArea(.all)
            VStack(spacing: 18) {
                Text("构图教练").font(.largeTitle).fontWeight(.bold).foregroundColor(.white)
                Text("新版 v9 · 12/15").font(.caption).fontWeight(.bold).foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.34))
                Text("点按钮进相机 · 若闪退重开看红字").font(.subheadline).foregroundColor(.gray)

                if let t = crashText {
                    ScrollView {
                        Text("上次闪退原因：\n\(t)")
                            .font(.caption).foregroundColor(.red)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(10)
                    }
                    .frame(maxHeight: 240)
                }

                Button {
                    CrashProbe.shared.install()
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
            }
            .padding()
        }
        .onAppear {
            crashText = CrashProbe.shared.consume()
            // 后台静默检查更新，失败无感
            UpdateChecker.shared.checkLatest { info in
                DispatchQueue.main.async { updateInfo = info }
            }
        }
        .alert("发现新版本", isPresented: Binding(
            get: { updateInfo != nil },
            set: { if !$0 { updateInfo = nil } }
        )) {
            Button("稍后", role: .cancel) { updateInfo = nil }
            Button("立即更新") {
                if let u = updateInfo { UpdateChecker.shared.install(u) }
            }
        } message: {
            Text("新版本 \(updateInfo?.tag ?? "") 已发布。\n点「立即更新」将跳转到巨魔安装，装完重新打开即可。\n\n\(String((updateInfo?.notes ?? "").prefix(120)))")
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
    var tilt: CGFloat = 0   // 画面倾斜角（度），全模式水平仪用
    var poseJoints: [Int: CGPoint] = [:]  // 人像骨架关节点(归一化,左上原点)
    var poseConns: [(Int, Int)] = []      // 人像骨架连线（对应关节下标）
}

/// 人像骨架关节点顺序（COCO 13 点）
private let JOINT_ORDER: [VNHumanBodyPoseObservation.JointName] = [
    .nose, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
    .leftWrist, .rightWrist, .leftHip, .rightHip, .leftKnee,
    .rightKnee, .leftAnkle, .rightAnkle
]
/// 骨架连线（对应 JOINT_ORDER 下标）
private let SKELETON: [(Int, Int)] = [
    (0, 1), (0, 2), (1, 2),                    // 头 - 双肩
    (1, 3), (3, 5),                            // 左臂
    (2, 4), (4, 6),                            // 右臂
    (1, 7), (2, 8), (7, 8),                    // 躯干
    (7, 9), (9, 11),                           // 左腿
    (8, 10), (10, 12)                          // 右腿
]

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

    /// 归一化(左上原点) -> 视图坐标：纯数学映射，不依赖预览层的元数据坐标换算
    /// （预览层坐标换算 API 在 session 未启动时会抛异常，是"一进相机就 SIGABRT"的高危点）
    private func viewPoint(_ n: CGPoint) -> CGPoint {
        let w = bounds.width, h = bounds.height
        let x = min(max(n.x, 0), 1) * w
        let y = min(max(n.y, 0), 1) * h
        return CGPoint(x: x, y: y)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.clear(bounds)
        let w = bounds.width, h = bounds.height
        guard w > 1, h > 1 else { return }

        let frameRect = bounds

        guard aiOn else { return }

        // 1) 成像框
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1)
        ctx.addRect(frameRect); ctx.strokePath()
        ctx.restoreGState()

        // 2) 三分线构图网格（炅图标志性九宫格）
        drawGrid(ctx, frameRect)

        // 3) 人像骨架引导线（炅图/可颂的人像姿势引导）
        if sceneMode == .portrait && !result.poseJoints.isEmpty {
            drawSkeleton(ctx, result.poseJoints, result.poseConns, frameRect)
        }

        // 4) 主体检测框（照片/通用模式的真实主体）
        if let r = result.subjectRect {
            drawSubjectBox(ctx, r, frameRect)
        }

        // 5) 水平仪（跟随重力的水平线 + 角度）
        if abs(result.tilt) > 0.3 {
            drawLevel(ctx, frameRect, tilt: result.tilt)
        }

        // 6) 屏幕中央固定准星（炅图核心）
        drawReticle(ctx, frameRect)

        // 7) 主体目标圈（移动对准的靶心）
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

    /// 三分线九宫格（淡白虚线）
    private func drawGrid(_ ctx: CGContext, _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.20).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 6])
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3
            let y = r.minY + r.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: r.minY)); ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 人像骨架：关节点 + 连线
    private func drawSkeleton(_ ctx: CGContext, _ joints: [Int: CGPoint], _ conns: [(Int, Int)], _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        for (a, b) in conns {
            guard let pa = joints[a], let pb = joints[b] else { continue }
            let va = viewPoint(pa), vb = viewPoint(pb)
            ctx.move(to: va); ctx.addLine(to: vb)
        }
        ctx.strokePath()
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.85).cgColor)
        for (_, p) in joints {
            let v = viewPoint(p)
            ctx.fillEllipse(in: CGRect(x: v.x - 2.5, y: v.y - 2.5, width: 5, height: 5))
        }
        ctx.restoreGState()
    }

    /// 主体检测框 + 四角标记
    private func drawSubjectBox(_ ctx: CGContext, _ nr: CGRect, _ r: CGRect) {
        let tl = viewPoint(CGPoint(x: nr.minX, y: nr.minY))
        let br = viewPoint(CGPoint(x: nr.maxX, y: nr.maxY))
        let box = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
        guard box.width > 8, box.height > 8 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(amber.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2)
        let corner = min(20, min(box.width, box.height) * 0.25)
        let pts: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: box.minX, y: box.minY), 1, 1),
            (CGPoint(x: box.maxX, y: box.minY), -1, 1),
            (CGPoint(x: box.minX, y: box.maxY), 1, -1),
            (CGPoint(x: box.maxX, y: box.maxY), -1, -1)
        ]
        for (p, sx, sy) in pts {
            ctx.move(to: CGPoint(x: p.x + sx * corner, y: p.y))
            ctx.addLine(to: p)
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + sy * corner))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 水平仪：过画面中心、随设备倾角旋转的辅助线 + 角度数值
    private func drawLevel(_ ctx: CGContext, _ r: CGRect, tilt: CGFloat) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let rad = tilt * CGFloat.pi / 180
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -rad)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [10, 6])
        let halfW = r.width * 0.42
        ctx.move(to: CGPoint(x: -halfW, y: 0)); ctx.addLine(to: CGPoint(x: halfW, y: 0))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        // 两端小圆点
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.7).cgColor)
        ctx.fillEllipse(in: CGRect(x: -halfW - 3, y: -3, width: 6, height: 6))
        ctx.fillEllipse(in: CGRect(x: halfW - 3, y: -3, width: 6, height: 6))
        ctx.restoreGState()
        // 角度文字
        let txt = String(format: "%.0f°", abs(tilt)) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.85)
        ]
        let ts = txt.size(withAttributes: attrs)
        txt.draw(at: CGPoint(x: c.x - ts.width / 2, y: c.y - 34), withAttributes: attrs)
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

        // 关键修复：四个控件必须先加入视图层级，否则下方约束因"无共同祖先"抛异常 → 一进相机就 SIGABRT 闪退
        view.addSubview(aiButton)
        view.addSubview(modeButton)
        view.addSubview(flipButton)
        view.addSubview(shutterButton)
        view.bringSubviewToFront(flashView)  // 闪光层保持最上方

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
    }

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
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        do { try handler.perform([request]) } catch { return }
        guard let obs = request.results?.first as? VNSaliencyImageObservation,
              let obj = obs.salientObjects?.first else {
            publish(makeResult(subject: CGPoint(x: 0.5, y: 0.5), hasSubject: false, extraGood: false))
            return
        }
        let bb = obj.boundingBox
        let center = CGPoint(x: bb.midX, y: 1 - bb.midY)  // Vision 左下 -> 左上
        let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
        let area = bb.width * bb.height
        let goodSize = area > 0.08 && area < 0.7
        var r = makeResult(subject: center, hasSubject: true, extraGood: goodSize, rect: rect)
        r.tilt = deviceTilt
        publish(r)
    }

    // 人像：Vision 姿态，圈套在髋中心
    private func detectPortrait(_ sb: CMSampleBuffer) {
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sb, options: [:])
        do { try handler.perform([request]) } catch { return }
        guard let obs = request.results?.first as? VNHumanBodyPoseObservation,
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
        // 收集骨架关节点（COCO 13 点）
        var joints: [Int: CGPoint] = [:]
        for (i, name) in JOINT_ORDER.enumerated() {
            if let p = pt(name) { joints[i] = p }
        }
        let hip = CGPoint(x: (lh.x + rh.x)/2, y: (lh.y + rh.y)/2)
        let bodyH = hip.y - nose.y
        let goodDist = bodyH > 0.18 && bodyH < 0.55
        var r = makeResult(subject: hip, hasSubject: true, extraGood: goodDist)
        r.poseJoints = joints
        r.poseConns = SKELETON
        r.tilt = deviceTilt
        publish(r)
    }

    // 风景：重力摆平
    private func detectScene() {
        let flat = abs(deviceTilt) <= 3
        var r = GuideResult()
        r.hasSubject = true
        r.subject = CGPoint(x: 0.5, y: 1.0/3)
        r.tilt = deviceTilt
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
