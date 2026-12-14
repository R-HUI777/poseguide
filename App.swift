import SwiftUI
import UIKit
import AVFoundation
import Photos
import Vision
import CoreMotion

// MARK: - App 入口

@main
struct PoseGuideApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView().ignoresSafeArea()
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

/// 场景模式
enum SceneMode: Int {
    case portrait = 0   // 人像
    case scene = 1      // 风景
    case object = 2     // 物品
}

/// 引导线模式
enum GuideLine: Int {
    case thirds = 0
    case spiral = 1
    case symmetry = 2
}

/// 一帧姿态快照：key=Vision关节名，value=归一化坐标(左上原点, x右y下, 0~1)
struct PoseSnapshot {
    var valid = false
    var joints: [VNHumanBodyPoseObservation.JointName: CGPoint] = [:]
}

/// 构图判断结果
struct GuideResult {
    var line1 = ""          // 主提示
    var line2 = ""          // 次提示
    var line3 = ""          // 补充
    var line1Good = false
    var line2Good = false
    var line3Good = false
    var score: Int? = nil
    var allGood = false
    var subject: CGPoint = CGPoint(x: 0.5, y: 0.5)  // 主体中心(归一化,左上原点)
    var target: CGPoint = CGPoint(x: 0.5, y: 0.5)   // 目标位(归一化,左上原点)

    // 风景模式：重心水平 + 目标三分线
    var horizonY: CGFloat? = nil
    var horizonTilt: CGFloat = 0

    // 物品模式：主体框感知结果
    var subjectRect: CGRect? = nil
}

// MARK: - 骨架连线 (COCO 17 点)

private let BONES: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
    (.nose, .leftEye), (.nose, .rightEye), (.leftEye, .leftEar), (.rightEye, .rightEar),
    (.leftShoulder, .rightShoulder),
    (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
    (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
    (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip),
    (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
    (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
]

/// 姿势模板：COCO 17 点归一化坐标(左上原点)。nil=关闭
private let POSES: [[CGPoint]?] = [
    nil,
    // 自然站
    [
        CGPoint(x: 0.50, y: 0.18), CGPoint(x: 0.48, y: 0.16), CGPoint(x: 0.52, y: 0.16),
        CGPoint(x: 0.46, y: 0.17), CGPoint(x: 0.54, y: 0.17),
        CGPoint(x: 0.43, y: 0.30), CGPoint(x: 0.57, y: 0.30),
        CGPoint(x: 0.40, y: 0.42), CGPoint(x: 0.60, y: 0.42),
        CGPoint(x: 0.38, y: 0.53), CGPoint(x: 0.62, y: 0.53),
        CGPoint(x: 0.46, y: 0.55), CGPoint(x: 0.54, y: 0.55),
        CGPoint(x: 0.46, y: 0.72), CGPoint(x: 0.54, y: 0.72),
        CGPoint(x: 0.45, y: 0.90), CGPoint(x: 0.55, y: 0.90)
    ],
    // 叉腰
    [
        CGPoint(x: 0.50, y: 0.18), CGPoint(x: 0.48, y: 0.16), CGPoint(x: 0.52, y: 0.16),
        CGPoint(x: 0.46, y: 0.17), CGPoint(x: 0.54, y: 0.17),
        CGPoint(x: 0.43, y: 0.30), CGPoint(x: 0.57, y: 0.30),
        CGPoint(x: 0.34, y: 0.42), CGPoint(x: 0.66, y: 0.42),
        CGPoint(x: 0.46, y: 0.55), CGPoint(x: 0.54, y: 0.55),
        CGPoint(x: 0.46, y: 0.55), CGPoint(x: 0.54, y: 0.55),
        CGPoint(x: 0.46, y: 0.72), CGPoint(x: 0.54, y: 0.72),
        CGPoint(x: 0.45, y: 0.90), CGPoint(x: 0.55, y: 0.90)
    ],
    // 举手
    [
        CGPoint(x: 0.50, y: 0.18), CGPoint(x: 0.48, y: 0.16), CGPoint(x: 0.52, y: 0.16),
        CGPoint(x: 0.46, y: 0.17), CGPoint(x: 0.54, y: 0.17),
        CGPoint(x: 0.43, y: 0.30), CGPoint(x: 0.57, y: 0.30),
        CGPoint(x: 0.40, y: 0.42), CGPoint(x: 0.70, y: 0.30),
        CGPoint(x: 0.38, y: 0.53), CGPoint(x: 0.75, y: 0.14),
        CGPoint(x: 0.46, y: 0.55), CGPoint(x: 0.54, y: 0.55),
        CGPoint(x: 0.46, y: 0.72), CGPoint(x: 0.54, y: 0.72),
        CGPoint(x: 0.45, y: 0.90), CGPoint(x: 0.55, y: 0.90)
    ]
]
private let POSE_NAMES = ["关", "自然站", "叉腰", "举手"]

/// 模板骨架连线（索引对应 POSES 的 17 点顺序）
private let POSE_BONES: [(Int, Int)] = [
    (0,1),(0,2),(1,3),(2,4),
    (5,6),
    (5,7),(7,9),(6,8),(8,10),
    (5,11),(6,12),(11,12),
    (11,13),(13,15),(12,14),(14,16)
]

// MARK: - 构图引导绘制层（炅图风格：中央固定准星 + 主体目标圈，移动对准）

final class CompositionOverlayView: UIView {
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    var sceneMode: SceneMode = .portrait
    var guideLine: GuideLine = .thirds
    var aiOn = false
    var pose = PoseSnapshot()
    var result = GuideResult()
    var poseTemplate: Int = 0

    private let amber = UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1)
    private let greenC = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }
    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    /// 归一化坐标(左上原点) -> 视图坐标（走 previewLayer 换算，自动处理 videoGravity 裁切）
    private func viewPoint(_ n: CGPoint) -> CGPoint {
        guard let layer = previewLayer else {
            return CGPoint(x: n.x * bounds.width, y: n.y * bounds.height)
        }
        let r = layer.layerRectConverted(fromMetadataOutputRect: CGRect(x: n.x, y: n.y, width: 0.001, height: 0.001))
        return r.origin
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.clear(bounds)
        let w = bounds.width, h = bounds.height
        guard w > 1, h > 1 else { return }

        // 成像画幅矩形（归一化 0..1 的四角映射到视图）
        let tl = viewPoint(CGPoint(x: 0, y: 0))
        let br = viewPoint(CGPoint(x: 1, y: 1))
        let frameRect = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)

        // 未开 AI：纯取景，不画任何引导
        guard aiOn else { return }

        // 引导线
        switch guideLine {
        case .thirds: drawThirds(ctx, frameRect)
        case .spiral: drawSpiral(ctx, frameRect)
        case .symmetry: drawSymmetry(ctx, frameRect)
        }

        // 炅图核心：屏幕中央固定准星
        drawReticle(ctx, frameRect)

        if sceneMode == .portrait {
            drawPortrait(ctx, frameRect)
        } else if sceneMode == .scene {
            drawScene(ctx, frameRect)
        } else {
            drawObject(ctx, frameRect)
        }
    }

    // MARK: 引导线

    private func drawThirds(_ ctx: CGContext, _ r: CGRect) {
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [6, 6])
        let p = UIBezierPath()
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3
            p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
            let y = r.minY + r.height * CGFloat(i) / 3
            p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.addPath(p.cgPath); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawSpiral(_ ctx: CGContext, _ r: CGRect) {
        let phi: CGFloat = (1 + sqrt(CGFloat(5))) / 2
        let b: CGFloat = log(phi) / (CGFloat.pi / 2)
        let cx = r.midX, cy = r.midY
        let a = max(r.width, r.height) * 0.02
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1.5)
        let p = UIBezierPath()
        var first = true
        var t = -CGFloat.pi * 3
        while t <= CGFloat.pi * 3 {
            let rad = a * exp(b * t)
            let x = cx + rad * cos(t), y = cy + rad * sin(t)
            if x < r.minX - 20 || x > r.maxX + 20 || y < r.minY - 20 || y > r.maxY + 20 {
                first = true; t += 0.04; continue
            }
            if first { p.move(to: CGPoint(x: x, y: y)); first = false }
            else { p.addLine(to: CGPoint(x: x, y: y)) }
            t += 0.04
        }
        ctx.addPath(p.cgPath); ctx.strokePath()
    }

    private func drawSymmetry(_ ctx: CGContext, _ r: CGRect) {
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1.5)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        ctx.addPath(p.cgPath); ctx.strokePath()
    }

    // MARK: 炅图核心——屏幕中央固定准星（十字 + 四个角标，类似相机对焦星）

    private func drawReticle(_ ctx: CGContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let gap: CGFloat = 9      // 中心十字半长
        let len: CGFloat = 20     // 十字总半长
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        let p = UIBezierPath()
        // 上下
        p.move(to: CGPoint(x: c.x, y: c.y - len)); p.addLine(to: CGPoint(x: c.x, y: c.y - gap))
        p.move(to: CGPoint(x: c.x, y: c.y + gap)); p.addLine(to: CGPoint(x: c.x, y: c.y + len))
        // 左右
        p.move(to: CGPoint(x: c.x - len, y: c.y)); p.addLine(to: CGPoint(x: c.x - gap, y: c.y))
        p.move(to: CGPoint(x: c.x + gap, y: c.y)); p.addLine(to: CGPoint(x: c.x + len, y: c.y))
        ctx.addPath(p.cgPath); ctx.strokePath()
        // 中心小点
        ctx.setFillColor(pink.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5))
        ctx.restoreGState()
    }

    // MARK: 主体目标圈（炅图：AI 在主体上画圈，移动手机让中央准星进圈）

    private func drawTargetRing(_ ctx: CGContext, _ center: CGPoint, locked: Bool, radius: CGFloat) {
        ctx.saveGState()
        let color = locked ? greenC : amber
        ctx.setLineWidth(locked ? 3.5 : 2.5)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineDash(phase: 0, lengths: locked ? [] : [9, 7])
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        // 圈内小十字（表示这里是目标点）
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(color.withAlphaComponent(0.8).cgColor)
        let k: CGFloat = radius * 0.32
        let p = UIBezierPath()
        p.move(to: CGPoint(x: center.x - k, y: center.y)); p.addLine(to: CGPoint(x: center.x + k, y: center.y))
        p.move(to: CGPoint(x: center.x, y: center.y - k)); p.addLine(to: CGPoint(x: center.x, y: center.y + k))
        ctx.addPath(p.cgPath); ctx.strokePath()
        if locked {
            // 到位：右上方对勾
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

    /// 从中央准星指向主体目标圈的虚线引导（告诉用户往哪挪手机）
    private func drawMoveHint(_ ctx: CGContext, from center: CGPoint, to target: CGPoint, radius: CGFloat) {
        let dx = target.x - center.x, dy = target.y - center.y
        let dist = sqrt(dx*dx + dy*dy)
        guard dist > radius + 12 else { return }
        let ux = dx / dist, uy = dy / dist
        let sx = center.x + ux * 24, sy = center.y + uy * 24
        let ex = target.x - ux * (radius + 6), ey = target.y - uy * (radius + 6)
        ctx.saveGState()
        ctx.setStrokeColor(amber.withAlphaComponent(0.85).cgColor)
        ctx.setFillColor(amber.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(2); ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [6, 6])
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

    // MARK: 人像：主体目标圈套在髋中心 + 移动对准

    private func drawPortrait(_ ctx: CGContext, _ r: CGRect) {
        // 姿势模板影子（可选）
        if poseTemplate > 0 && poseTemplate < POSES.count, let kps = POSES[poseTemplate] {
            ctx.saveGState()
            ctx.setAlpha(0.5)
            ctx.setStrokeColor(amber.cgColor)
            ctx.setLineWidth(3)
            ctx.setLineDash(phase: 0, lengths: [8, 7])
            let path = UIBezierPath()
            for (a, b) in POSE_BONES {
                let pa = viewPoint(kps[a]), pb = viewPoint(kps[b])
                path.move(to: pa); path.addLine(to: pb)
            }
            ctx.addPath(path.cgPath); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.restoreGState()
        }

        guard pose.valid else { return }

        let s = viewPoint(result.subject)
        let radius: CGFloat = max(34, min(54, bounds.width * 0.075))
        drawTargetRing(ctx, s, locked: result.allGood, radius: radius)
        if !result.allGood {
            drawMoveHint(ctx, from: CGPoint(x: r.midX, y: r.midY), to: s, radius: radius)
        }
    }

    // MARK: 风景：中央准星 + 目标三分线 + 摆平刻度（炅图水平矫正）

    private func drawScene(_ ctx: CGContext, _ r: CGRect) {
        let targetY = r.minY + r.height / 3
        // 目标三分线
        ctx.saveGState()
        ctx.setLineWidth(2)
        ctx.setStrokeColor(greenC.withAlphaComponent(result.allGood ? 1 : 0.6).cgColor)
        ctx.setLineDash(phase: 0, lengths: result.allGood ? [] : [6, 7])
        ctx.move(to: CGPoint(x: r.minX, y: targetY)); ctx.addLine(to: CGPoint(x: r.maxX, y: targetY)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()

        if let hy = result.horizonY {
            let y = r.minY + r.height * hy
            let tiltRad = result.horizonTilt * CGFloat.pi / 180
            let half = r.width / 2
            let dx = cos(tiltRad) * half
            let dy = sin(tiltRad) * half
            let color = result.allGood ? greenC : amber
            ctx.saveGState()
            ctx.setLineWidth(result.allGood ? 4 : 2.5)
            ctx.setStrokeColor(color.cgColor)
            ctx.move(to: CGPoint(x: r.midX - dx, y: y - dy))
            ctx.addLine(to: CGPoint(x: r.midX + dx, y: y + dy)); ctx.strokePath()
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: r.midX - dx - 4, y: y - dy - 4, width: 8, height: 8))
            ctx.fillEllipse(in: CGRect(x: r.midX + dx - 4, y: y + dy - 4, width: 8, height: 8))
            ctx.restoreGState()
            // 竖直移动引导
            if !result.allGood && abs(targetY - y) > 16 {
                drawMoveHint(ctx, from: CGPoint(x: r.midX, y: y), to: CGPoint(x: r.midX, y: targetY), radius: 6)
            }
        }
    }

    // MARK: 物品：主体目标圈套在显著性中心 + 移动对准

    private func drawObject(_ ctx: CGContext, _ r: CGRect) {
        // 目标位（画面中心方框，淡）
        let c = CGPoint(x: r.midX, y: r.midY)
        let side = min(r.width, r.height) * 0.46
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineDash(phase: 0, lengths: [5, 6])
        ctx.addRect(CGRect(x: c.x - side/2, y: c.y - side/2, width: side, height: side)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()

        if let rect = result.subjectRect {
            let tl = viewPoint(CGPoint(x: rect.minX, y: rect.minY))
            let br = viewPoint(CGPoint(x: rect.maxX, y: rect.maxY))
            let box = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
            let good = result.allGood
            ctx.saveGState()
            ctx.setLineWidth(good ? 3.5 : 2.5)
            ctx.setStrokeColor((good ? greenC : amber).cgColor)
            ctx.setLineDash(phase: 0, lengths: good ? [] : [9, 7])
            ctx.addRect(box); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            // 四角对焦标
            let corner: CGFloat = min(box.width, box.height) * 0.22
            ctx.setLineWidth(3)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.85).cgColor)
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1),
                (box.minX, box.maxY, 1, -1), (box.maxX, box.maxY, -1, -1)
            ]
            for (x, y, sx, sy) in corners {
                ctx.move(to: CGPoint(x: x + corner*sx, y: y)); ctx.addLine(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x, y: y + corner*sy)); ctx.strokePath()
            }
            ctx.restoreGState()
            if !good {
                drawMoveHint(ctx, from: c, to: viewPoint(result.subject), radius: min(box.width, box.height) * 0.5)
            }
        }
    }
}

// MARK: - 美学评分表盘

final class ScoreRingView: UIView {
    var score: Int? = nil {
        didSet { setNeedsDisplay() }
    }
    override init(frame: CGRect) {
        super.init(frame: frame); commonInit()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder); commonInit()
    }
    private func commonInit() {
        backgroundColor = UIColor.black.withAlphaComponent(0.45)
        layer.cornerRadius = 12
        isOpaque = false
    }
    override func draw(_ rect: CGRect) {
        guard let s = score, let ctx = UIGraphicsGetCurrentContext() else { return }
        let cx = rect.width / 2, cy = rect.height * 0.42
        let radius = min(rect.width, rect.height) * 0.32
        ctx.setLineWidth(6)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.15).cgColor)
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: -CGFloat.pi/2, endAngle: CGFloat.pi*3/2, clockwise: false)
        ctx.strokePath()

        let color: UIColor
        let label: String
        if s >= 85 { color = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1); label = "优秀" }
        else if s >= 70 { color = UIColor(red: 0.62, green: 0.88, blue: 0.42, alpha: 1); label = "良好" }
        else if s >= 50 { color = UIColor(red: 1.0, green: 0.82, blue: 0.29, alpha: 1); label = "一般" }
        else { color = UIColor(red: 1.0, green: 0.52, blue: 0.38, alpha: 1); label = "待调整" }
        ctx.setStrokeColor(color.cgColor)
        let end = -CGFloat.pi/2 + CGFloat.pi*2*CGFloat(s)/100
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: -CGFloat.pi/2, endAngle: end, clockwise: false)
        ctx.strokePath()

        let num = "\(s)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 22),
            .foregroundColor: color
        ]
        let ts = num.size(withAttributes: attrs)
        num.draw(at: CGPoint(x: cx - ts.width/2, y: cy - ts.height/2), withAttributes: attrs)

        let lab = label as NSString
        let lattrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10),
            .foregroundColor: UIColor.white.withAlphaComponent(0.7)
        ]
        let ls = lab.size(withAttributes: lattrs)
        lab.draw(at: CGPoint(x: cx - ls.width/2, y: rect.height - 16), withAttributes: lattrs)
    }
}

// MARK: - 相机控制器

final class CameraViewController: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {

    // 会话与输出
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.h.poseguide.session")
    private let videoQueue = DispatchQueue(label: "com.h.poseguide.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let poseRequest = VNDetectHumanBodyPoseRequest()
    private let saliencyRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
    private let motionManager = CMMotionManager()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var currentInput: AVCaptureDeviceInput?
    private var isSessionConfigured = false
    private var isCapturing = false
    private var frameCounter = 0

    // 状态
    private var isFront = true
    private var sceneMode: SceneMode = .portrait
    private var guideLine: GuideLine = .thirds
    private var aiActive = false
    private var poseTemplate = 0
    private var smoothScore: Float? = nil
    private var deviceTilt: CGFloat = 0

    // 界面
    private let overlayView = CompositionOverlayView()
    private let scoreView = ScoreRingView()
    private let flashView = UIView()
    private let hintLabel = UILabel()
    private let aiButton = UIButton(type: .system)
    private let modeButton = UIButton(type: .system)
    private let guideButton = UIButton(type: .system)
    private let poseButton = UIButton(type: .system)
    private let flipButton = UIButton(type: .system)
    private let shutterButton = UIButton(type: .custom)
    private var hintWorkItem: DispatchWorkItem?

    // 炅图风格：顶部教程条
    private let tutorialCard = UIView()
    private let tutorialStep = UILabel()
    private let tutorialTitle = UILabel()
    private let tutorialDesc = UILabel()

    private let green = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
    private let pink = UIColor(red: 1.0, green: 0.42, blue: 0.62, alpha: 1)

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupPreview()
        setupUI()
        observeAppLifecycle()
        startMotion()
        requestCameraAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
        overlayView.frame = view.bounds
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        motionManager.stopDeviceMotionUpdates()
    }

    // MARK: 预览

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = view.bounds
        view.layer.insertSublayer(previewLayer, at: 0)
        overlayView.previewLayer = previewLayer
    }

    // MARK: 界面（炅图相机风格）

    private func setupUI() {
        overlayView.frame = view.bounds
        view.addSubview(overlayView)

        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        // 顶部教程卡（炅图：移动画面对准主体 3/4）
        tutorialCard.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        tutorialCard.layer.cornerRadius = 14
        tutorialCard.clipsToBounds = true
        view.addSubview(tutorialCard)

        tutorialStep.font = UIFont.boldSystemFont(ofSize: 13)
        tutorialStep.textColor = pink
        tutorialStep.textAlignment = .center
        tutorialCard.addSubview(tutorialStep)

        tutorialTitle.font = UIFont.boldSystemFont(ofSize: 17)
        tutorialTitle.textColor = .white
        tutorialTitle.textAlignment = .center
        tutorialCard.addSubview(tutorialTitle)

        tutorialDesc.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        tutorialDesc.textColor = UIColor.white.withAlphaComponent(0.72)
        tutorialDesc.textAlignment = .center
        tutorialDesc.numberOfLines = 2
        tutorialCard.addSubview(tutorialDesc)

        // 底部临时提示（拍照反馈等）
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)

        // 评分环
        view.addSubview(scoreView)

        // 按钮（炅图风格文案）
        aiButton.setTitle("✦ 人像构图", for: .normal)
        modeButton.setTitle("👤 人像", for: .normal)
        guideButton.setTitle("⊞ 三分线", for: .normal)
        poseButton.setTitle("🕺 姿势:关", for: .normal)
        flipButton.setTitle("🔄 翻转", for: .normal)

        styleChipButton(aiButton, active: false)
        styleChipButton(modeButton, active: false)
        styleChipButton(guideButton, active: false)
        styleChipButton(poseButton, active: false)
        styleChipButton(flipButton, active: false)

        aiButton.addTarget(self, action: #selector(toggleAI), for: .touchUpInside)
        modeButton.addTarget(self, action: #selector(toggleMode), for: .touchUpInside)
        guideButton.addTarget(self, action: #selector(cycleGuide), for: .touchUpInside)
        poseButton.addTarget(self, action: #selector(cyclePose), for: .touchUpInside)
        flipButton.addTarget(self, action: #selector(flip), for: .touchUpInside)

        // 快门（大白圆）
        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 5
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)

        // 布局：顶部教程 + 评分
        tutorialCard.translatesAutoresizingMaskIntoConstraints = false
        tutorialStep.translatesAutoresizingMaskIntoConstraints = false
        tutorialTitle.translatesAutoresizingMaskIntoConstraints = false
        tutorialDesc.translatesAutoresizingMaskIntoConstraints = false
        scoreView.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        let pad: CGFloat = 20
        NSLayoutConstraint.activate([
            tutorialCard.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            tutorialCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 26),
            tutorialCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -96),
            tutorialCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 84),

            tutorialStep.topAnchor.constraint(equalTo: tutorialCard.topAnchor, constant: 10),
            tutorialStep.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            tutorialStep.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),

            tutorialTitle.topAnchor.constraint(equalTo: tutorialStep.bottomAnchor, constant: 3),
            tutorialTitle.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            tutorialTitle.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),

            tutorialDesc.topAnchor.constraint(equalTo: tutorialTitle.bottomAnchor, constant: 4),
            tutorialDesc.leadingAnchor.constraint(equalTo: tutorialCard.leadingAnchor, constant: 12),
            tutorialDesc.trailingAnchor.constraint(equalTo: tutorialCard.trailingAnchor, constant: -12),
            tutorialDesc.bottomAnchor.constraint(equalTo: tutorialCard.bottomAnchor, constant: -10),

            scoreView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            scoreView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: pad),
            scoreView.widthAnchor.constraint(equalToConstant: 64),
            scoreView.heightAnchor.constraint(equalToConstant: 76),

            hintLabel.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -64),
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.9)
        ])

        // 底部：第一行功能按钮 + 第二行模式切换 + 快门
        let row1 = UIStackView(arrangedSubviews: [poseButton, guideButton, flipButton])
        row1.axis = .horizontal; row1.distribution = .fillEqually; row1.spacing = 10

        let row2 = UIStackView(arrangedSubviews: [aiButton, modeButton])
        row2.axis = .horizontal; row2.distribution = .fillEqually; row2.spacing = 10

        let spacerL = UIView(), spacerR = UIView()
        let shutterRow = UIStackView(arrangedSubviews: [spacerL, shutterButton, spacerR])
        shutterRow.axis = .horizontal; shutterRow.distribution = .equalCentering; shutterRow.alignment = .center

        [row1, row2, shutterRow].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        NSLayoutConstraint.activate([
            shutterRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            shutterRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            shutterRow.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            spacerL.widthAnchor.constraint(equalTo: shutterButton.widthAnchor),
            spacerR.widthAnchor.constraint(equalTo: shutterButton.widthAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 74),
            shutterButton.heightAnchor.constraint(equalToConstant: 74),

            row2.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            row2.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            row2.bottomAnchor.constraint(equalTo: shutterRow.topAnchor, constant: -16),

            row1.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            row1.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            row1.bottomAnchor.constraint(equalTo: row2.topAnchor, constant: -10)
        ])

        refreshTutorial()
    }

    private func styleChipButton(_ button: UIButton, active: Bool) {
        button.backgroundColor = active ? pink.withAlphaComponent(0.9) : UIColor.black.withAlphaComponent(0.5)
        button.setTitleColor(active ? .black : .white, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        button.layer.cornerRadius = 19
        button.heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    private func refreshChips() {
        aiButton.backgroundColor = aiActive ? pink.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.5)
        aiButton.setTitleColor(aiActive ? .black : .white, for: .normal)
        aiButton.setTitle(aiActive ? "✦ 引导中" : "✦ 人像构图", for: .normal)

        let modeOn = aiActive
        modeButton.backgroundColor = modeOn ? green.withAlphaComponent(0.85) : UIColor.black.withAlphaComponent(0.5)
        modeButton.setTitleColor(modeOn ? .black : .white, for: .normal)

        poseButton.backgroundColor = poseTemplate > 0 ? green.withAlphaComponent(0.4) : UIColor.black.withAlphaComponent(0.5)
        guideButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        flipButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    }

    // MARK: 交互

    @objc private func toggleAI() {
        aiActive = !aiActive
        smoothScore = nil
        scoreView.score = nil
        overlayView.aiOn = aiActive
        if !aiActive { overlayView.pose = PoseSnapshot(); overlayView.result = GuideResult() }
        refreshChips()
        refreshTutorial()
    }

    @objc private func toggleMode() {
        sceneMode = SceneMode(rawValue: (sceneMode.rawValue + 1) % 3) ?? .portrait
        let names = ["👤 人像", "🏞 风景", "🖍 物品"]
        modeButton.setTitle(names[sceneMode.rawValue], for: .normal)
        smoothScore = nil
        scoreView.score = nil
        overlayView.sceneMode = sceneMode
        overlayView.result = GuideResult()
        overlayView.setNeedsDisplay()
        refreshTutorial()
    }

    @objc private func cycleGuide() {
        guideLine = GuideLine(rawValue: (guideLine.rawValue + 1) % 3) ?? .thirds
        let names = ["⊞ 三分线", "◉ 螺旋", "＋ 对称"]
        guideButton.setTitle(names[guideLine.rawValue], for: .normal)
        overlayView.guideLine = guideLine
        overlayView.setNeedsDisplay()
    }

    @objc private func cyclePose() {
        poseTemplate = (poseTemplate + 1) % POSES.count
        poseButton.setTitle("🕺 姿势:" + POSE_NAMES[poseTemplate], for: .normal)
        poseButton.backgroundColor = poseTemplate > 0 ? green.withAlphaComponent(0.4) : UIColor.black.withAlphaComponent(0.5)
        overlayView.poseTemplate = poseTemplate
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

    // MARK: 提示文案（炅图风格教程卡）

    private func showHint(_ text: String) {
        hintWorkItem?.cancel()
        hintLabel.text = text
        hintLabel.alpha = 1
        let item = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.hintLabel.alpha = 0 }
        }
        hintWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    private func refreshTutorial() {
        if !aiActive {
            tutorialStep.text = "准备"
            tutorialTitle.text = "✦ 点「人像构图」开始"
            tutorialDesc.text = "开启后，移动手机让中央准星进圈"
            return
        }
        switch sceneMode {
        case .portrait:
            tutorialStep.text = "人像 · 对准主体"
            tutorialTitle.text = "移动画面对准主体"
            tutorialDesc.text = "转动手机，让中央准星进入人物圈"
        case .scene:
            tutorialStep.text = "风景 · 摆平对齐"
            tutorialTitle.text = "把地平线放上三分线"
            tutorialDesc.text = "保持手机水平，绿虚线为目标位"
        case .object:
            tutorialStep.text = "物品 · 对准主体"
            tutorialTitle.text = "移动画面对准物品"
            tutorialDesc.text = "转动手机，让准星进入主体框"
        }
    }

    // MARK: 相机配置

    private func requestCameraAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            reconfigureCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self = self else { return }
                if granted { self.reconfigureCamera() }
            }
        default:
            showHint("请在设置中允许使用相机")
        }
    }

    private func reconfigureCamera() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let position: AVCaptureDevice.Position = self.isFront ? .front : .back
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }

            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            if !self.isSessionConfigured {
                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    // 不强制 .quality，避免高分辨率拍照内存峰值导致老设备闪退
                    self.photoOutput.maxPhotoQualityPrioritization = .balanced
                }
                if self.session.canAddOutput(self.videoOutput) {
                    self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    self.videoOutput.alwaysDiscardsLateVideoFrames = true
                    self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                    self.session.addOutput(self.videoOutput)
                }
                self.isSessionConfigured = true
            }

            if let current = self.currentInput { self.session.removeInput(current) }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.currentInput = input
            }
            // 输出连接方向固定竖屏（用 output 的老 API，避开 iOS17 才有的预览层连接属性）
            if let conn = self.videoOutput.connection(with: .video) {
                if conn.isVideoOrientationSupported { conn.videoOrientation = .portrait }
            }
            if let conn = self.photoOutput.connection(with: .video) {
                if conn.isVideoOrientationSupported { conn.videoOrientation = .portrait }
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
            if !self.session.isRunning && self.isSessionConfigured { self.session.startRunning() }
        }
    }

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    @objc private func appWillResignActive() { stopSession() }
    @objc private func appDidBecomeActive() { startSession() }

    // MARK: - Vision 逐帧检测（按场景分派）

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard aiActive else { return }
        frameCounter += 1
        if frameCounter % 3 != 0 { return }   // 节流：约每 3 帧检测一次，省电

        switch sceneMode {
        case .portrait: detectPortrait(sampleBuffer)
        case .scene:    detectScene()
        case .object:   detectObject(sampleBuffer)
        }
    }

    /// 把判断结果统一发布到界面（骨架/框、评分、文案）
    private func publish(_ result: GuideResult, pose: PoseSnapshot? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let p = pose { self.overlayView.pose = p }
            self.overlayView.result = result
            self.overlayView.setNeedsDisplay()
            if let s = result.score {
                if let old = self.smoothScore { self.smoothScore = old * 0.65 + Float(s) * 0.35 }
                else { self.smoothScore = Float(s) }
                self.scoreView.score = Int(self.smoothScore ?? 0)
            } else {
                self.scoreView.score = nil
                self.smoothScore = nil
            }
            // 炅图教程卡：步骤 + 主标题 + 描述
            self.tutorialStep.text = String(format: "%@ %d/4", stepPrefix(), result.allGood ? 4 : (result.subject.x == 0.5 && result.subject.y == 0.5 ? 1 : 3))
            self.tutorialTitle.text = result.line1
            self.tutorialDesc.text = result.line2
            self.tutorialStep.textColor = result.allGood ? self.green : self.pink
        }
    }

    private func stepPrefix() -> String {
        switch sceneMode {
        case .portrait: return "对准主体"
        case .scene: return "摆平对齐"
        case .object: return "对准物品"
        }
    }

    // MARK: 人像：Vision 姿态
    private func detectPortrait(_ sampleBuffer: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, options: [:])
        do { try handler.perform([poseRequest]) } catch { return }

        guard let observation = poseRequest.results?.first as? VNHumanBodyPoseObservation else {
            publish(GuideResult())
            return
        }
        var snap = PoseSnapshot()
        snap.valid = true
        if let dict = try? observation.recognizedPoints(.all) {
            for (name, point) in dict {
                if point.confidence > 0.2 {
                    snap.joints[name] = CGPoint(x: CGFloat(point.location.x), y: CGFloat(1 - point.location.y))
                }
            }
        }
        publish(evaluate(pose: snap), pose: snap)
    }

    // MARK: 风景：重力传感器摆平
    private func detectScene() {
        publish(evaluateScene(tilt: deviceTilt))
    }

    // MARK: 物品：Vision 显著性检测主体框
    private func detectObject(_ sampleBuffer: CMSampleBuffer) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, options: [:])
        do { try handler.perform([saliencyRequest]) } catch { return }

        guard let obs = saliencyRequest.results?.first as? VNSaliencyImageObservation,
              let salient = obs.salientObjects?.first else {
            publish(GuideResult())
            return
        }
        let bb = salient.boundingBox
        let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
        publish(evaluateObject(rect: rect))
    }

    // MARK: 构图判断

    private func evaluate(pose p: PoseSnapshot) -> GuideResult {
        var r = GuideResult()
        guard let nose = p.joints[.nose],
              let lh = p.joints[.leftHip], let rh = p.joints[.rightHip],
              let ls = p.joints[.leftShoulder], let rs = p.joints[.rightShoulder] else {
            r.line1 = "未检测到人物，站进画面"
            r.line2 = "让整个人进入取景框"
            return r
        }

        let hx = (lh.x + rh.x) / 2
        let hy = (lh.y + rh.y) / 2
        let noseY = nose.y
        let bodyH = hy - noseY

        r.subject = CGPoint(x: hx, y: hy)
        r.target = CGPoint(x: 0.5, y: 0.5)

        // ① 水平居中（准星进圈）
        var goodH = false
        if hx < 0.40 { r.line1 = "人物偏左 → 手机向左移" }
        else if hx > 0.60 { r.line1 = "人物偏右 → 手机向右移" }
        else { r.line1 = "水平居中"; goodH = true }

        // ② 远近
        var goodD = false
        if bodyH < 0.18 { r.line2 = "人有点远，靠近一点" }
        else if bodyH > 0.55 { r.line2 = "人有点近，退后一点" }
        else { r.line2 = "距离合适"; goodD = true }

        // ③ 机位高低
        var goodV = false
        if noseY < 0.25 { r.line3 = "头偏上，手机抬高一点" }
        else if noseY > 0.45 { r.line3 = "头偏下，手机放低一点" }
        else { r.line3 = "机位高度合适"; goodV = true }

        r.line1Good = goodH; r.line2Good = goodD; r.line3Good = goodV
        r.allGood = goodH && goodD && goodV
        if r.allGood {
            r.line1 = "✓ 构图到位，可以拍"
            r.line2 = "准星已进圈，保持住"
            r.line3 = ""
        }

        let sC = band(hx, 0.40, 0.60, 0.10)
        let sD = band(bodyH, 0.18, 0.55, 0.05)
        let sA = band(noseY, 0.25, 0.45, 0.06)
        var sT: CGFloat = 1
        let dx = abs(rs.x - ls.x)
        if dx > 0.001 { sT = band(abs(rs.y - ls.y) / dx, 0, 0.12, 0.10) }
        let weighted = 0.28*sC + 0.27*sD + 0.25*sA + 0.20*sT
        let worst = min(sC, sD, sA, sT)
        let score = weighted * (0.55 + 0.45*worst) * 100
        r.score = Int(max(0, min(100, score)))
        return r
    }

    private func evaluateScene(tilt: CGFloat) -> GuideResult {
        var r = GuideResult()
        let a = abs(tilt)
        let flat = a <= 3

        var goodFlat = false
        if tilt > 3 { r.line1 = "画面右低 ↻ 手机向左转摆平" }
        else if tilt < -3 { r.line1 = "画面左低 ↺ 手机向右转摆平" }
        else { r.line1 = "✓ 端平了"; goodFlat = true }

        r.line2 = "把地平线对齐上方绿虚线"
        r.horizonY = 1.0 / 3
        r.horizonTilt = tilt
        r.line3 = goodFlat ? "保持住，可以拍" : "先摆平手机"
        r.line1Good = goodFlat; r.line2Good = goodFlat; r.line3Good = goodFlat
        r.allGood = goodFlat
        if goodFlat { r.line1 = "✓ 水平到位，对齐地平线即可拍" }

        let sFlat = band(a, 0, 3, 5)
        r.score = Int(max(0, min(100, sFlat * 100)))
        return r
    }

    private func evaluateObject(rect: CGRect) -> GuideResult {
        var r = GuideResult()
        let cx = rect.midX, cy = rect.midY
        let area = rect.width * rect.height
        r.subjectRect = rect
        r.subject = CGPoint(x: cx, y: cy)
        r.target = CGPoint(x: 0.5, y: 0.5)

        var goodH = false
        if cx < 0.40 { r.line1 = "主体偏左 → 手机向左移" }
        else if cx > 0.60 { r.line1 = "主体偏右 → 手机向右移" }
        else { r.line1 = "✓ 主体水平居中"; goodH = true }

        var goodSize = false
        if area < 0.10 { r.line2 = "主体偏小，靠近一点" }
        else if area > 0.55 { r.line2 = "主体太满，退后留点空间" }
        else { r.line2 = "主体大小合适"; goodSize = true }

        var goodV = false
        if cy < 0.30 { r.line3 = "主体偏上，镜头略抬高" }
        else if cy > 0.70 { r.line3 = "主体偏下，镜头略放低" }
        else { r.line3 = "上下位置合适"; goodV = true }

        r.line1Good = goodH; r.line2Good = goodSize; r.line3Good = goodV
        r.allGood = goodH && goodSize && goodV
        if r.allGood {
            r.line1 = "✓ 构图到位，可以拍"
            r.line2 = "准星已进主体框，保持住"
            r.line3 = ""
        }

        let sC = band(cx, 0.40, 0.60, 0.10)
        let sS = band(area, 0.10, 0.55, 0.06)
        let sV = band(cy, 0.30, 0.70, 0.10)
        let weighted = 0.40*sC + 0.32*sS + 0.28*sV
        let worst = min(sC, sS, sV)
        let score = weighted * (0.55 + 0.45*worst) * 100
        r.score = Int(max(0, min(100, score)))
        return r
    }

    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self = self, let m = motion else { return }
            let g = m.gravity
            let rad = atan2(Double(g.x), Double(-g.y))
            self.deviceTilt = CGFloat(rad * 180.0 / Double.pi)
        }
    }

    private func band(_ x: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ falloff: CGFloat) -> CGFloat {
        if x >= lo && x <= hi { return 1 }
        let d = x < lo ? (lo - x) : (x - hi)
        return exp(-0.5 * pow(d / falloff, CGFloat(2)))
    }

    // MARK: 拍照（防闪退：不设 flashMode、不强制最高画质、系统相册直接写入）

    private func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning, !self.isCapturing else { return }
            self.isCapturing = true
            let settings = AVCapturePhotoSettings()
            // 不主动设置 flashMode：前置无闪光灯的设备上设置它会崩溃
            self.photoOutput.capturePhoto(with: settings, delegate: self)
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
        // 用系统相册直接写入：无需再次请求权限，避免授权回调竞态
        UIImageWriteToSavedPhotosAlbum(image, self, #selector(image(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func image(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        DispatchQueue.main.async {
            if error == nil {
                self.showHint("✓ 已保存到相册")
            } else {
                self.showHint("没有相册权限，请在设置中允许")
            }
        }
    }
}
