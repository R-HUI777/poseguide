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
    var line1 = ""          // 主提示（左右/地平线/主体）
    var line2 = ""          // 次提示（距离/曝光/背景）
    var line3 = ""          // 机位/摆平/补充
    var line1Good = false
    var line2Good = false
    var line3Good = false
    var score: Int? = nil
    var allGood = false
    var subject: CGPoint = CGPoint(x: 0.5, y: 0.5)  // 主体中心(归一化,左上原点)
    var target: CGPoint = CGPoint(x: 0.5, y: 0.5)   // 目标位(归一化,左上原点)

    // 风景模式：地平线感知结果
    var horizonY: CGFloat? = nil     // 检测到的地平线 y(归一化,左上原点)，nil=未检测到
    var horizonTilt: CGFloat = 0     // 地平线倾角(度)，正=右端偏低

    // 物品模式：主体框感知结果
    var subjectRect: CGRect? = nil   // 检测到的主体框(归一化,左上原点)，nil=未检测到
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

// MARK: - 构图引导绘制层

final class CompositionOverlayView: UIView {
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    var sceneMode: SceneMode = .portrait
    var guideLine: GuideLine = .thirds
    var aiOn = false
    var pose = PoseSnapshot()
    var result = GuideResult()
    var poseTemplate: Int = 0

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

        // 未开 AI：只显示三分线网格（尊重用户开关）
        if !aiOn {
            drawThirds(ctx, frameRect)
            return
        }

        // 画幅外压暗，明确"拍到的范围"
        let dim = UIBezierPath(rect: bounds)
        dim.append(UIBezierPath(rect: frameRect))
        dim.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.40).setFill()
        dim.fill()

        // 引导线
        switch guideLine {
        case .thirds: drawThirds(ctx, frameRect)
        case .spiral: drawSpiral(ctx, frameRect)
        case .symmetry: drawSymmetry(ctx, frameRect)
        }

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
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [6, 5])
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
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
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
        for fx in [0.382, 0.618] {
            for fy in [0.382, 0.618] {
                let px = r.minX + r.width * CGFloat(fx)
                let py = r.minY + r.height * CGFloat(fy)
                ctx.addArc(center: CGPoint(x: px, y: py), radius: 4, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
                ctx.strokePath()
            }
        }
    }

    private func drawSymmetry(_ ctx: CGContext, _ r: CGRect) {
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1.5)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        ctx.addPath(p.cgPath); ctx.strokePath()
        ctx.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 6, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
        ctx.strokePath()
    }

    // MARK: 人像：姿势影子 + 骨架 + 箭头 + 到位框

    private func drawPortrait(_ ctx: CGContext, _ r: CGRect) {
        // 姿势模板影子
        if poseTemplate > 0 && poseTemplate < POSES.count, let kps = POSES[poseTemplate] {
            ctx.saveGState()
            ctx.setAlpha(0.55)
            ctx.setStrokeColor(UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1).cgColor)
            ctx.setLineWidth(4)
            ctx.setLineDash(phase: 0, lengths: [9, 7])
            let path = UIBezierPath()
            for (a, b) in POSE_BONES {
                let pa = viewPoint(kps[a]), pb = viewPoint(kps[b])
                path.move(to: pa); path.addLine(to: pb)
            }
            ctx.addPath(path.cgPath); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.restoreGState()
        }

        guard pose.valid else {
            drawTarget(ctx, result.target, locked: false)
            return
        }

        // 实时骨架
        ctx.setLineWidth(3)
        ctx.setStrokeColor(UIColor(red: 0.31, green: 0.78, blue: 0.98, alpha: 1).cgColor)
        let bones = UIBezierPath()
        for (a, b) in BONES {
            guard let pa = pose.joints[a], let pb = pose.joints[b] else { continue }
            bones.move(to: viewPoint(pa)); bones.addLine(to: viewPoint(pb))
        }
        ctx.addPath(bones.cgPath); ctx.strokePath()
        ctx.setFillColor(UIColor(red: 1.0, green: 0.52, blue: 0.38, alpha: 1).cgColor)
        for (_, pt) in pose.joints {
            let v = viewPoint(pt)
            ctx.fillEllipse(in: CGRect(x: v.x - 3, y: v.y - 3, width: 6, height: 6))
        }

        // 主体中心 -> 画面中心：箭头 + 到位锁定框
        let s = viewPoint(result.subject)
        let t = viewPoint(result.target)
        if !result.allGood {
            drawArrow(ctx, from: s, to: t)
        }
        drawTarget(ctx, result.target, locked: result.allGood)
    }

    // MARK: 风景：真实地平线 + 目标三分线 + 摆平箭头（对标炅图水平矫正）
    private func drawScene(_ ctx: CGContext, _ r: CGRect) {
        // 目标地平线：上三分线（炅图推荐放这里）
        let targetY = r.minY + r.height / 3
        ctx.setLineWidth(2)
        ctx.setStrokeColor(UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 0.55).cgColor)
        ctx.setLineDash(phase: 0, lengths: [6, 7])
        ctx.move(to: CGPoint(x: r.minX, y: targetY)); ctx.addLine(to: CGPoint(x: r.maxX, y: targetY)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // 真实检测到的地平线：跟随画面倾斜，到位变绿加粗
        if let hy = result.horizonY {
            let y = r.minY + r.height * hy
            let tiltRad = result.horizonTilt * CGFloat.pi / 180
            let half = r.width / 2
            let dx = cos(tiltRad) * half
            let dy = sin(tiltRad) * half   // 正=右端偏低，屏幕 y 向下
            ctx.setLineWidth(result.allGood ? 4 : 3)
            let lineColor = result.allGood
                ? UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)
                : UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1)
            ctx.setStrokeColor(lineColor.cgColor)
            ctx.setLineDash(phase: 0, lengths: result.allGood ? [CGFloat]() : [11, 6])
            ctx.move(to: CGPoint(x: r.midX - dx, y: y - dy))
            ctx.addLine(to: CGPoint(x: r.midX + dx, y: y + dy))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            // 端点小圆点
            ctx.setFillColor(lineColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: r.midX - dx - 4, y: y - dy - 4, width: 8, height: 8))
            ctx.fillEllipse(in: CGRect(x: r.midX + dx - 4, y: y + dy - 4, width: 8, height: 8))

            // 未到位：从真实地平线中点指向目标线的箭头 + 摆平提示
            if !result.allGood {
                let from = CGPoint(x: r.midX, y: y)
                let to = CGPoint(x: r.midX, y: targetY)
                if abs(to.y - from.y) > 16 { drawArrow(ctx, from: from, to: to) }
            }
        } else {
            // 未检测到地平线：显示目标位提示圈
            drawTarget(ctx, CGPoint(x: 0.5, y: 1.0/3), locked: false)
        }

        // 到位：右上角画摆平勾
        if result.allGood {
            let cx = r.maxX - 34, cy = r.minY + 34, rad: CGFloat = 15
            ctx.setLineWidth(3)
            ctx.setStrokeColor(UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1).cgColor)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: rad, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
            ctx.strokePath()
            let p = UIBezierPath()
            p.move(to: CGPoint(x: cx - rad*0.45, y: cy))
            p.addLine(to: CGPoint(x: cx - rad*0.1, y: cy + rad*0.4))
            p.addLine(to: CGPoint(x: cx + rad*0.5, y: cy - rad*0.42))
            ctx.addPath(p.cgPath); ctx.strokePath()
        }
    }

    // MARK: 物品：真实主体框 + 四角标记 + 居中箭头（对标可颂主体识别）
    private func drawObject(_ ctx: CGContext, _ r: CGRect) {
        // 目标位（画面中心方框）
        let t = viewPoint(result.target)
        let side = min(r.width, r.height) * 0.5
        let targetBox = CGRect(x: t.x - side/2, y: t.y - side/2, width: side, height: side)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineDash(phase: 0, lengths: [5, 6])
        ctx.addRect(targetBox); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // 真实检测到的主体框
        if let rect = result.subjectRect {
            let tl = viewPoint(CGPoint(x: rect.minX, y: rect.minY))
            let br = viewPoint(CGPoint(x: rect.maxX, y: rect.maxY))
            let box = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
            let good = result.allGood
            ctx.setLineWidth(good ? 4 : 2.5)
            ctx.setStrokeColor((good ? UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1) : UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1)).cgColor)
            ctx.setLineDash(phase: 0, lengths: good ? [CGFloat]() : [10, 7])
            ctx.addRect(box); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            // 四角加粗标记（像专业相机的对焦框）
            let c: CGFloat = min(box.width, box.height) * 0.22
            ctx.setLineWidth(3.5)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1),
                (box.minX, box.maxY, 1, -1), (box.maxX, box.maxY, -1, -1)
            ]
            for (x, y, sx, sy) in corners {
                ctx.move(to: CGPoint(x: x + c*sx, y: y)); ctx.addLine(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x, y: y + c*sy)); ctx.strokePath()
            }

            // 未到位：主体中心 -> 画面中心箭头
            if !good {
                drawArrow(ctx, from: viewPoint(result.subject), to: t)
            }
        } else {
            drawTarget(ctx, result.target, locked: false)
        }
    }

    // MARK: 通用绘制

    private func drawArrow(_ ctx: CGContext, from: CGPoint, to: CGPoint) {
        let dx = to.x - from.x, dy = to.y - from.y
        let dist = sqrt(dx*dx + dy*dy)
        if dist < 24 { return }
        let ux = dx / dist, uy = dy / dist
        let gap = min(dist * 0.28, 46)
        let sx = from.x + ux * gap, sy = from.y + uy * gap
        let ex = to.x - ux * 26, ey = to.y - uy * 26
        ctx.setStrokeColor(UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1).cgColor)
        ctx.setFillColor(UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1).cgColor)
        ctx.setLineWidth(3); ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [9, 7])
        ctx.move(to: CGPoint(x: sx, y: sy)); ctx.addLine(to: CGPoint(x: ex, y: ey)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let ah: CGFloat = max(13, min(24, bounds.width * 0.022))
        let ang = atan2(ey - sy, ex - sx)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: ex, y: ey))
        p.addLine(to: CGPoint(x: ex - ah*cos(ang-0.5), y: ey - ah*sin(ang-0.5)))
        p.addLine(to: CGPoint(x: ex - ah*cos(ang+0.5), y: ey - ah*sin(ang+0.5)))
        p.close(); ctx.addPath(p.cgPath); ctx.fillPath()
    }

    private func drawTarget(_ ctx: CGContext, _ norm: CGPoint, locked: Bool) {
        let c = viewPoint(norm)
        let radius: CGFloat = max(24, min(42, bounds.width * 0.036))
        ctx.setLineWidth(3)
        if locked {
            ctx.setStrokeColor(UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1).cgColor)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.addArc(center: c, radius: radius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
            ctx.strokePath()
            let p = UIBezierPath()
            p.move(to: CGPoint(x: c.x - radius*0.46, y: c.y))
            p.addLine(to: CGPoint(x: c.x - radius*0.08, y: c.y + radius*0.42))
            p.addLine(to: CGPoint(x: c.x + radius*0.52, y: c.y - radius*0.44))
            ctx.addPath(p.cgPath); ctx.strokePath()
        } else {
            ctx.setStrokeColor(UIColor(red: 1.0, green: 0.78, blue: 0.34, alpha: 1).cgColor)
            ctx.setLineDash(phase: 0, lengths: [7, 6])
            ctx.addArc(center: c, radius: radius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            let p = UIBezierPath()
            p.move(to: CGPoint(x: c.x - radius*0.34, y: c.y)); p.addLine(to: CGPoint(x: c.x + radius*0.34, y: c.y))
            p.move(to: CGPoint(x: c.x, y: c.y - radius*0.34)); p.addLine(to: CGPoint(x: c.x, y: c.y + radius*0.34))
            ctx.addPath(p.cgPath); ctx.strokePath()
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
        backgroundColor = UIColor.black.withAlphaComponent(0.5)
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
    private var deviceTilt: CGFloat = 0   // 设备画面倾斜角(度)，来自重力传感器，正=右端偏低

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

    private let green = UIColor(red: 0.29, green: 0.88, blue: 0.54, alpha: 1)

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
        shutterButton.layer.cornerRadius = shutterButton.bounds.width / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    // MARK: 预览

    private func setupPreview() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = view.bounds
        view.layer.insertSublayer(previewLayer, at: 0)
        overlayView.previewLayer = previewLayer
    }

    // MARK: 界面

    private func setupUI() {
        overlayView.frame = view.bounds
        view.addSubview(overlayView)

        flashView.frame = view.bounds
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        hintLabel.text = "点「AI构图」开始引导"
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        hintLabel.layer.cornerRadius = 11
        hintLabel.clipsToBounds = true
        hintLabel.numberOfLines = 3
        view.addSubview(hintLabel)

        aiButton.setTitle("✦ AI构图", for: .normal)
        modeButton.setTitle("👤 人像", for: .normal)
        guideButton.setTitle("⊞ 三分线", for: .normal)
        poseButton.setTitle("🕺 姿势:关", for: .normal)
        flipButton.setTitle("🔄 翻转", for: .normal)
        styleButton(aiButton)
        styleButton(modeButton)
        styleButton(guideButton)
        styleButton(poseButton)
        styleButton(flipButton)

        aiButton.addTarget(self, action: #selector(toggleAI), for: .touchUpInside)
        modeButton.addTarget(self, action: #selector(toggleMode), for: .touchUpInside)
        guideButton.addTarget(self, action: #selector(cycleGuide), for: .touchUpInside)
        poseButton.addTarget(self, action: #selector(cyclePose), for: .touchUpInside)
        flipButton.addTarget(self, action: #selector(flip), for: .touchUpInside)

        shutterButton.backgroundColor = .white
        shutterButton.layer.borderWidth = 4
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
        shutterButton.addTarget(self, action: #selector(shutterDown), for: .touchDown)
        shutterButton.addTarget(self, action: #selector(shutterUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)

        let row1 = UIStackView(arrangedSubviews: [aiButton, modeButton, guideButton])
        row1.axis = .horizontal; row1.distribution = .fillEqually; row1.spacing = 8
        let row2 = UIStackView(arrangedSubviews: [poseButton, flipButton])
        row2.axis = .horizontal; row2.distribution = .fillEqually; row2.spacing = 8
        let spacer = UIView()
        let row3 = UIStackView(arrangedSubviews: [spacer, shutterButton, spacer])
        row3.axis = .horizontal; row3.distribution = .equalCentering; row3.alignment = .center

        [row1, row2, row3, scoreView].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        let pad: CGFloat = 20
        NSLayoutConstraint.activate([
            hintLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            hintLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),

            scoreView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            scoreView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: pad),
            scoreView.widthAnchor.constraint(equalToConstant: 66),
            scoreView.heightAnchor.constraint(equalToConstant: 78),

            row1.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            row1.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            row1.bottomAnchor.constraint(equalTo: row2.topAnchor, constant: -8),

            row2.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            row2.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            row2.bottomAnchor.constraint(equalTo: row3.topAnchor, constant: -12),

            row3.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
            row3.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
            row3.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72)
        ])
        refreshHint()
    }

    private func styleButton(_ button: UIButton) {
        button.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        button.layer.cornerRadius = 18
        button.heightAnchor.constraint(equalToConstant: 38).isActive = true
    }

    // MARK: 交互

    @objc private func toggleAI() {
        aiActive = !aiActive
        smoothScore = nil
        aiButton.backgroundColor = aiActive ? green.withAlphaComponent(0.85) : UIColor.black.withAlphaComponent(0.5)
        overlayView.aiOn = aiActive
        if !aiActive { overlayView.pose = PoseSnapshot(); scoreView.score = nil }
        refreshHint()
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
        refreshHint()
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
        if !aiActive {
            hintLabel.text = "✦ 点「AI构图」开始引导"
            return
        }
        switch sceneMode {
        case .portrait: hintLabel.text = "站进画面，AI 会指引你移动"
        case .scene: hintLabel.text = "🏞 把地平线放在三分线，保持手机水平"
        case .object: hintLabel.text = "🖍 把主体放进方框，留白、背景干净"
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
                    self.photoOutput.maxPhotoQualityPrioritization = .quality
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
            // 输出连接方向固定竖屏（老 API，避免用 iOS17 的 previewLayer.connection）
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
            var text = result.line1
            if !result.line2.isEmpty { text += "\n" + result.line2 }
            if !result.line3.isEmpty { text += "\n" + result.line3 }
            self.hintLabel.text = text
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
        // Vision 坐标：原点左下、y 向上。转成左上原点归一化坐标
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

    // MARK: 风景：重力传感器摆平（不需要 Vision，读设备倾角即可）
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
        // Vision boundingBox 原点在左下，转左上原点归一化
        let bb = salient.boundingBox
        let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
        publish(evaluateObject(rect: rect))
    }

    // MARK: 构图判断（逻辑与网页版一致）

    private func evaluate(pose p: PoseSnapshot) -> GuideResult {
        var r = GuideResult()
        guard let nose = p.joints[.nose],
              let lh = p.joints[.leftHip], let rh = p.joints[.rightHip],
              let ls = p.joints[.leftShoulder], let rs = p.joints[.rightShoulder] else {
            r.line1 = "未检测到人物，站进画面"
            return r
        }

        let hx = (lh.x + rh.x) / 2
        let hy = (lh.y + rh.y) / 2
        let noseY = nose.y
        let bodyH = hy - noseY       // 头到髋，反映远近

        r.subject = CGPoint(x: hx, y: hy)
        r.target = CGPoint(x: 0.5, y: 0.5)

        // ① 水平居中
        var goodH = false
        if hx < 1.0/3 { r.line1 = "人物偏左 → 手机向左移" }
        else if hx > 2.0/3 { r.line1 = "人物偏右 → 手机向右移" }
        else { r.line1 = "水平居中，很好"; goodH = true }

        // ② 远近
        var goodD = false
        var distText = ""
        if bodyH < 0.18 { distText = "人有点远，靠近一点" }
        else if bodyH > 0.55 { distText = "人有点近，退后一点" }
        else { distText = "距离合适"; goodD = true }

        // ③ 机位高低
        var goodV = false
        var vText = ""
        if noseY < 0.25 { vText = "头偏上，手机抬高一点" }
        else if noseY > 0.45 { vText = "头偏下，手机放低一点" }
        else { vText = "机位高度合适"; goodV = true }

        r.line2 = distText
        r.line3 = vText
        r.line1Good = goodH
        r.line2Good = goodD
        r.line3Good = goodV
        r.allGood = goodH && goodD && goodV
        if r.allGood {
            r.line1 = "✓ 构图到位，可以拍"
            r.line2 = ""
            r.line3 = "保持住"
        }

        // 四维度美学评分
        let sC = band(hx, 1.0/3, 2.0/3, 0.10)
        let sD = band(bodyH, 0.18, 0.55, 0.05)
        let sA = band(noseY, 0.25, 0.45, 0.06)
        var sT: CGFloat = 1
        let dx = abs(rs.x - ls.x)
        if dx > 0.001 {
            sT = band(abs(rs.y - ls.y) / dx, 0, 0.12, 0.10)
        }
        let weighted = 0.28*sC + 0.27*sD + 0.25*sA + 0.20*sT
        let worst = min(sC, sD, sA, sT)
        let score = weighted * (0.55 + 0.45*worst) * 100
        r.score = Int(max(0, min(100, score)))
        return r
    }

    // MARK: 风景构图判断：摆平优先 + 地平线落在上三分线
    private func evaluateScene(tilt: CGFloat) -> GuideResult {
        var r = GuideResult()
        let a = abs(tilt)
        let flat = a <= 3          // 3° 以内视为端平

        // ① 摆平（炅图核心的水平矫正）
        var goodFlat = false
        if tilt > 3 {
            r.line1 = "画面右低 ↻ 手机向左转一点摆平"
        } else if tilt < -3 {
            r.line1 = "画面左低 ↺ 手机向右转一点摆平"
        } else {
            r.line1 = "✓ 端平了"
            goodFlat = true
        }

        // ② 地平线位置：无图像地平线时，用三分线作为目标引导，提示用户对准
        r.line2 = "把地平线对齐上方的绿虚线"
        r.horizonY = 1.0 / 3
        r.horizonTilt = tilt

        r.line3 = goodFlat ? "保持住，可以拍" : "先摆平手机"
        r.line1Good = goodFlat
        r.line2Good = goodFlat
        r.line3Good = goodFlat
        r.allGood = goodFlat
        if goodFlat {
            r.line1 = "✓ 水平到位，对齐地平线即可拍"
        }

        // 评分：摆平为主
        let sFlat = band(a, 0, 3, 5)
        r.score = Int(max(0, min(100, sFlat * 100)))
        return r
    }

    // MARK: 物品构图判断：主体居中 + 占比合适（对标可颂主体识别）
    private func evaluateObject(rect: CGRect) -> GuideResult {
        var r = GuideResult()
        let cx = rect.midX, cy = rect.midY
        let area = rect.width * rect.height
        r.subjectRect = rect
        r.subject = CGPoint(x: cx, y: cy)
        r.target = CGPoint(x: 0.5, y: 0.5)

        // ① 水平居中
        var goodH = false
        if cx < 0.38 { r.line1 = "主体偏左 → 手机向左移" }
        else if cx > 0.62 { r.line1 = "主体偏右 → 手机向右移" }
        else { r.line1 = "✓ 主体水平居中"; goodH = true }

        // ② 占比（太小主体不清，太满没有留白）
        var goodSize = false
        var sizeText = ""
        if area < 0.10 { sizeText = "主体偏小，靠近一点" }
        else if area > 0.55 { sizeText = "主体太满，退后留点空间" }
        else { sizeText = "主体大小合适"; goodSize = true }

        // ③ 垂直位置（主体落在中线附近）
        var goodV = false
        var vText = ""
        if cy < 0.30 { vText = "主体偏上，镜头略抬高" }
        else if cy > 0.70 { vText = "主体偏下，镜头略放低" }
        else { vText = "上下位置合适"; goodV = true }

        r.line2 = sizeText
        r.line3 = vText
        r.line1Good = goodH
        r.line2Good = goodSize
        r.line3Good = goodV
        r.allGood = goodH && goodSize && goodV
        if r.allGood {
            r.line1 = "✓ 构图到位，可以拍"
            r.line2 = ""
            r.line3 = "主体居中、留白合适"
        }

        // 三维度评分
        let sC = band(cx, 0.38, 0.62, 0.10)
        let sS = band(area, 0.10, 0.55, 0.06)
        let sV = band(cy, 0.30, 0.70, 0.10)
        let weighted = 0.40*sC + 0.32*sS + 0.28*sV
        let worst = min(sC, sS, sV)
        let score = weighted * (0.55 + 0.45*worst) * 100
        r.score = Int(max(0, min(100, score)))
        return r
    }

    // MARK: 设备姿态：重力传感器驱动风景模式摆平
    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self = self, let m = motion else { return }
            // 画面绕光轴的倾斜角：重力在屏幕平面的投影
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

    // MARK: 拍照

    private func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning, !self.isCapturing else { return }
            self.isCapturing = true
            let settings = AVCapturePhotoSettings()
            settings.flashMode = .off
            if self.photoOutput.maxPhotoQualityPrioritization == .quality {
                settings.photoQualityPrioritization = .quality
            }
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
        saveToLibrary(image)
    }

    private func saveToLibrary(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self?.showHint("没有相册写入权限，请在设置中允许") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                DispatchQueue.main.async {
                    self?.showHint(success ? "✓ 已保存到相册" : "保存失败，请稍后重试")
                }
            }
        }
    }
}
