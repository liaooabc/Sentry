import AppKit
import SwiftUI

/// 「重新扫描」前的液态聚合符号：3 个圆点散开、靠近时长出"颈部"融成一体，
/// 复刻参考录屏的水滴观感。做法走 Core Image 的 goo：白色实心圆 → 高斯模糊 →
/// alpha 过阈值；相邻圆模糊后的 alpha 尾部叠加越过阈值处，就形成连接的颈部。
/// 纯位图滤镜、图很小（约 32px），每帧开销可忽略；CIContext / CIFilter 一律复用，
/// 不在 60Hz 里重建。颜色走参数：压在蓝条上画白色，否则跟随前景色。
struct MetaballSpinner: NSViewRepresentable {
    /// 循环相位 0...1
    let phase: CGFloat
    /// 扫描中才有聚散动画；空闲静态聚合为一个圆
    let active: Bool
    /// 压在蓝色进度条上时画白色
    let tinted: Bool
    /// 扫描态画系统强调色（默认系统蓝），比白色更显眼
    var accent: Bool = false

    func makeNSView(context: Context) -> MetaballView {
        let v = MetaballView()
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ v: MetaballView, context: Context) {
        v.phase = phase
        v.active = active
        v.tinted = tinted
        v.accent = accent
        v.needsDisplay = true
    }
}

final class MetaballView: NSView {
    var phase: CGFloat = 0
    var active = false
    var tinted = false
    var accent = false

    private let ci = CIContext(options: nil)
    private let blurFilter = CIFilter(name: "CIGaussianBlur")!
    private let threshold = CIFilter(name: "CIColorMatrix")!

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height)
        let px = max(16, Int(side * 2))
        let scale = CGFloat(px) / side
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let off = CGContext(data: nil, width: px, height: px,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        off.setFillColor(NSColor.white.cgColor)

        for c in Self.layout(phase: phase, active: active, side: side) {
            let r = c.r * scale
            off.fillEllipse(in: CGRect(x: c.x * scale - r, y: c.y * scale - r,
                                       width: r * 2, height: r * 2))
        }
        guard let raw = off.makeImage() else { return }

        blurFilter.setValue(CIImage(cgImage: raw), forKey: kCIInputImageKey)
        blurFilter.setValue(CGFloat(px) * 0.11, forKey: kCIInputRadiusKey)
        guard let blurred = blurFilter.outputImage else { return }

        // alpha' = 19α − 9：把模糊后的软边压成锐利轮廓（CSS goo 的 contrast 那一步）。
        threshold.setValue(blurred, forKey: kCIInputImageKey)
        threshold.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
        threshold.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
        threshold.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
        threshold.setValue(CIVector(x: 0, y: 0, z: 0, w: 19), forKey: "inputAVector")
        threshold.setValue(CIVector(x: 0, y: 0, z: 0, w: -9), forKey: "inputBiasVector")
        guard let goo = threshold.outputImage else { return }

        let extent = CGRect(x: 0, y: 0, width: px, height: px)
        guard let mask = ci.createCGImage(goo, from: extent) else { return }

        let rect = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2,
                          width: side, height: side)
        ctx.saveGState()
        ctx.draw(mask, in: rect)
        // sourceIn：只保留 goo 形状内的部分，再染色。
        // 扫描态用系统强调色（默认系统蓝）；空闲用前景色；压蓝条上用白色。
        ctx.setBlendMode(.sourceIn)
        let fill: NSColor = accent ? .controlAccentColor : (tinted ? .white : .labelColor)
        ctx.setFillColor(fill.cgColor)
        ctx.fill(rect)
        ctx.restoreGState()
    }

    /// 3 个圆的半径与圆心（设计坐标，中心在 side/2）。
    /// spread=0 三者重合为一个大圆；spread=1 缩成 3 个分开的小圆并缓慢旋转。
    private static func layout(phase: CGFloat, active: Bool,
                               side: CGFloat) -> [(x: CGFloat, y: CGFloat, r: CGFloat)] {
        let t = active ? phase : 0
        let spread = spreadCurve(t)
        let c = side / 2
        let big = side * 0.29
        let small = [side * 0.17, side * 0.15, side * 0.14]
        let orbit = side * 0.26 * spread
        let rot = t * .pi * 2 * 1.2
        var out: [(x: CGFloat, y: CGFloat, r: CGFloat)] = []
        for i in 0..<3 {
            let a = rot + CGFloat(i) * .pi * 2 / 3
            let r = big + (small[i] - big) * spread
            out.append((c + cos(a) * orbit, c + sin(a) * orbit, r))
        }
        return out
    }

    /// 0~1 的聚散曲线：静止 → 散开 → 短暂保持 → 聚拢 → 静止，两段用 smoothstep 衔接。
    /// 静止单圆只留首尾极短一段（合计约 4%，一闪而过），散开更早、聚拢一路收到末尾，
    /// 时间几乎都花在三圆散开与融合上。
    private static func spreadCurve(_ t: CGFloat) -> CGFloat {
        func ease(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
        switch t {
        case ..<0.02: return 0
        case ..<0.30: return ease((t - 0.02) / 0.28)
        case ..<0.50: return 1
        case ..<0.98: return 1 - ease((t - 0.50) / 0.48)
        default: return 0
        }
    }
}
