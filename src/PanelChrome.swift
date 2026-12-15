import AppKit
import SwiftUI

/// 面板的玻璃材质、扫描进度胶囊、搜索框等外观组件。从 ContentView.swift 原样搬来
/// （纯搬家，不改行为）。被 ContentView 用到的类型一律 internal（同模块可见）。


// MARK: - 玻璃

/// 列表的滚动边缘效果（macOS 26 的液态玻璃）：内容滑到面板最上 / 最下那一段时，
/// 由系统再做一层渐进模糊 + 淡出。它贴着 ScrollView 自己的边界生效，而顶栏/底栏
/// 现在是浮在列表上的，所以单靠它看不出「从按钮背后越走越糊」——那部分由 EdgeBlurStrip 补。
struct ScrollEdgeBlur: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // .soft 太透，滚到条底下的内容还看得清；.hard 是系统工具栏那档，糊得更实
            content.scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
        } else {
            content
        }
    }
}

/// 顶栏 / 底栏背后的边缘虚化：一层系统材质，用垂直渐变把强度从边缘往里递减。
/// 这样行从按钮背后穿过时不是「清楚地贴过去」，而是越靠近面板顶/底越糊、往里逐渐清晰。
/// 只放在列表和按钮之间，不盖按钮本身，所以控件始终是清楚的。
struct EdgeBlurStrip: View {
    let edge: Edge

    var body: some View {
        let strong = edge == .top ? UnitPoint.top : UnitPoint.bottom
        let weak = edge == .top ? UnitPoint.bottom : UnitPoint.top
        Rectangle()
            // .regular 还挡不住从玻璃按钮里透出来的字，换成更实的一档；
            // 渐变把不透明度压住，免得整条变成实心色块。
            .fill(.thickMaterial)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.92), location: 0),
                        .init(color: .black.opacity(0.72), location: 0.4),
                        .init(color: .black.opacity(0.2), location: 0.72),
                        .init(color: .black.opacity(0), location: 1)
                    ],
                    startPoint: strong,
                    endPoint: weak
                )
            )
            .allowsHitTesting(false)
    }
}

/// 自绘玻璃按钮的悬停明暗：鼠标经过时叠一层中性色（深色下变亮、浅色下变暗）
struct ScanHoverTint: ViewModifier {
    @ObservedObject var box: HoverBox
    func body(content: Content) -> some View {
        content.background {
            Capsule()
                .fill(Color.primary.opacity(box.on ? 0.09 : 0))
                .animation(.easeOut(duration: 0.12), value: box.on)
        }
    }
}

/// 顶栏「排序 / 搜索」的悬停明暗。跟 ScanHoverTint 同一个观感、同一份透明度，
/// 区别只是叠在玻璃**上面**：这两颗的玻璃垫在 Menu / Button 底下，
/// 指针事件被上面那层吃掉，interactive 的悬停高亮永远不亮。
struct BarHoverTint: ViewModifier {
    @ObservedObject var box: HoverBox
    func body(content: Content) -> some View {
        content.overlay {
            Capsule()
                .fill(Color.primary.opacity(box.on ? 0.09 : 0))
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.12), value: box.on)
        }
    }
}

/// 底栏「扫描」胶囊：自绘玻璃（悬停由 interactive 给），宽度能精确控制
struct ScanGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}

/// 扫描胶囊状态。ObservableObject：本机 SwiftUI 宏插件不可用，@State 编不过。
/// 关键：**只由 service.userScanning 启动** —— 只有用户主动扫描才走进度、菜单呼吸。
/// 结束时通过 sentryScanTailBegin/End 通知菜单栏：呼吸要跟进度条一起补满再停，
/// 不能检测一结束就停（进度条还要匀速走好几秒）。后台静默检测不触发动画。
final class ScanPhase: ObservableObject {
    @Published var started: Date?
    @Published var finishedAt: Date?
    /// 菜单停下那一刻的进度，完成动画从这里补到 100%
    @Published var finishFrom: CGFloat = 0
    /// 收尾淡出：补满并停留后置起，视图据此把蓝条淡出回空闲
    @Published var fadingOut = false
    @Published var pressed = false
    /// 真实检测进度（service.progress = 已完成数/总数）。不再推动显示，
    /// 只用来兜底「检测真结束了但结束信号迟到/丢失」的情况。
    @Published var real: CGFloat = 0

    /// 收尾三段：补满 → 停留 → 淡出。补满沿用扫描中的匀速速率（见 finishDuration），
    /// 不再固定 0.45s 一把梭——那样从低值跳到 100% 会「蹦」。
    static let doneHold: TimeInterval = 0.35   // 100% 停留
    static let doneFade: TimeInterval = 0.25   // 淡出回空闲
    /// 本次补满的时长：剩余量 / 匀速速率。不设上限——扫得快时进度条低，
    /// 收尾仍按同一速率走完，全程匀速；只钳 0.15s 下限避免临门一脚太拖。
    @Published private var finishDuration: TimeInterval = 0.45

    /// 扫描中：全程匀速，单一速率，不再分「前段猛冲 / 后段爬行」。
    /// 目标 13 秒左右匀速走到 95%（约 7.3%/s），真实进度只用来兜底，
    /// 不让条在末尾几乎停住。封顶 95%——最后 5% 留给「检测真的结束」
    /// 才补满，条绝不会自己先爬到 100% 卡住。
    private static let scanCeiling: CGFloat = 0.95
    private static let scanRate: CGFloat = 0.95 / 13   // 全程恒定 ≈ 7.3%/s
    private static let slowRate: CGFloat = 0.003       // 到 95% 后兜底极慢爬行 0.3%/s
    private static let softCap: CGFloat = 0.99         // 慢爬封顶，留最后一点给结束补满

    /// 显示状态：只在 progress(at:) 里按帧演进，TimelineView 每帧调用它。
    /// 不用 @Published —— TimelineView 自己每帧刷新，不需要发布触发重绘。
    private var display: CGFloat = 0
    private var lastNow: Date?
    /// 真实进度已到 100% 的时刻：用来兜底检测结束信号迟到/丢失的情况
    private var realFullSince: Date?
    /// 已经派了一次「补收尾」，别每帧都派
    private var finishScheduled = false

    /// 点状加载圈动画：平均约 1.2 圈/秒，叠加正弦摆动让转速时快时慢
    /// （约 0.35～1.9 圈/秒），同时整体按呼吸节奏放大—缩小。
    /// 收尾淡出开始时把角度和缩放冻结在当前值，回空闲后归零/还原。
    /// 呼吸与转速共用同一个周期，想做「流光」感：
    /// 放大过程慢转、缩小过程快转（速度 = 基础 - k·cosθ，
    /// θ 在 0→π/2 是放大、π/2→3π/2 是缩小）。
    /// 1.9 秒一个呼吸周期，转速约 0.05～0.9 圈/秒，收缩中段最快。
    private static let spinDegPerSec: Double = 170
    private static let spinWobbleDeg: Double = 46
    private static let breathPeriod: TimeInterval = 1.9
    private static let pulseAmp: Double = 0.17
    private var spinFrozen: Double = 0
    private var scaleFrozen: Double = 1

    /// 本帧加载圈的角度（度）与呼吸缩放（1 为原大）。
    /// 符号位置固定，靠变速自转 + 放大缩小的呼吸感体现"在扫"。
    func spinner(at now: Date) -> (angle: Double, scale: Double) {
        if fadingOut { return (spinFrozen, scaleFrozen) }
        guard let started else { return (0, 1) }
        let e = max(0, now.timeIntervalSince(started))
        let theta = 2 * .pi * e / Self.breathPeriod
        // scale = 1 + amp·sinθ：θ 0→π/2 放大、π/2→3π/2 缩小。
        // 角度取 -sinθ 项 → 转速 = 基础 - k·cosθ：
        // 放大阶段（cos>0）慢转，缩小阶段（cos<0）快转，收缩中段最快。
        let angle = e * Self.spinDegPerSec
            - Self.spinWobbleDeg * sin(theta)
        let scale = 1 + Self.pulseAmp * sin(theta)
        return (angle, scale)
    }

    /// checking 变化：true 开始、false 完成。跟菜单动画完全同一个源。
    func update(checking now: Bool) {
        if now, started == nil || finishedAt != nil {
            // 新一轮开始：清掉上一轮残留（含真实进度与匀速跟随状态）
            started = Date()
            finishedAt = nil
            finishFrom = 0
            real = 0
            display = 0
            lastNow = nil
            realFullSince = nil
            finishScheduled = false
            spinFrozen = 0
            scaleFrozen = 1
        } else if !now, finishedAt == nil, started != nil {
            finish()
        }
    }

    /// 检测结束：finishFrom 取当前显示值（不跳变），然后补满 → 停留 → 淡出 → 回空闲。
    /// gen 守卫：期间又开了新一轮就放弃这次收尾，不会把新轮的进度清掉。
    private func finish() {
        guard finishedAt == nil else { return }
        finishScheduled = false
        finishFrom = display
        // 剩余量按同一个匀速速率换算成时长：不管检测多快结束，
        // 收尾都沿用扫描段的速率走完，整条线从头到尾一个速度，不会蹦。
        let remain = max(0, 1 - display)
        finishDuration = max(TimeInterval(remain / Self.scanRate), 0.15)
        finishedAt = Date()
        // 通知菜单栏「收尾开始」：呼吸继续，直到补满+停留+淡出全结束再停。
        NotificationCenter.default.post(name: .sentryScanTailBegin, object: nil)
        let gen = started
        DispatchQueue.main.asyncAfter(deadline: .now() + finishDuration + Self.doneHold) {
            [weak self] in
            guard let self, self.started == gen, self.finishedAt != nil else { return }
            // 加载圈在淡出开始时冻结在当前角度与缩放，别在淡出途中突然跳回去
            if let started = self.started {
                let e = max(0, Date().timeIntervalSince(started))
                let theta = 2 * .pi * e / Self.breathPeriod
                self.spinFrozen = e * Self.spinDegPerSec
                    - Self.spinWobbleDeg * sin(theta)
                self.scaleFrozen = 1 + Self.pulseAmp * sin(theta)
            }
            // 淡出由补满动画完成后的一个标记驱动（见 progress(at:)）
            self.fadingOut = true
        }
        DispatchQueue.main.asyncAfter(
            deadline: .now() + finishDuration + Self.doneHold + Self.doneFade
        ) { [weak self] in
            guard let self, self.started == gen else { return }
            self.started = nil
            self.finishedAt = nil
            self.finishFrom = 0
            self.fadingOut = false
            self.spinFrozen = 0
            self.scaleFrozen = 1
            self.realFullSince = nil
            self.finishScheduled = false
            // 收尾彻底结束：菜单栏可以停呼吸、恢复静态图了。
            NotificationCenter.default.post(name: .sentryScanTailEnd, object: nil)
        }
    }

    /// TimelineView 每帧调用。扫描中匀速推进，完成后从 finishFrom 补到 100%。
    /// 返回恒定在 0...1，绝不超过 100%。
    func progress(at now: Date, checking: Bool) -> CGFloat {
        guard let started else { return 0 }
        if let finishedAt {
            // 补满走线性（匀速），和扫描段的速率观感一致；easeOut 会让收尾突然加速。
            let t = min(max(now.timeIntervalSince(finishedAt) / finishDuration, 0), 1)
            return min(1, finishFrom + (1 - finishFrom) * CGFloat(t))
        }

        // 面板关掉再打开时，SwiftUI 的 onChange(of: checking) 可能已经错过
        // checking=false 的那一次变化，于是本地一直停在「扫描中」。
        // 这里用 service 的真实状态每帧对一次账：一旦确认检测已经结束，
        // 就补一次收尾。不能在渲染中改 @Published，派到下一个 runloop。
        if !checking, !finishScheduled {
            finishScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.finishScheduled = false
                guard self.finishedAt == nil, self.started != nil else { return }
                self.finish()
            }
        }

        // 帧间隔钳到 50ms：面板从后台切回来时别让一帧跳过一大截
        let dt = lastNow.map { min(max(now.timeIntervalSince($0), 0), 0.05) } ?? 0
        lastNow = now

        // 全程匀速：固定速率推进，不看真实进度、不分段，前面不再冲。
        // 到 95% 后若检测还没结束，转成极慢爬行（0.3%/s）封顶 99%，
        // 让条始终在动，同时把最后一点留给「检测结束」的补满动画。
        if display < Self.scanCeiling {
            display = min(Self.scanCeiling, display + CGFloat(dt) * Self.scanRate)
        } else {
            display = min(Self.softCap, display + CGFloat(dt) * Self.slowRate)
        }

        // 兜底：真实进度已 100% 但结束信号迟到/丢失 → 0.6 秒后自己收尾，
        // 绝不让条停在 95% 或满格死等。正常情况结束信号先到，这条不触发。
        if real >= 1 {
            if realFullSince == nil { realFullSince = now }
            else if now.timeIntervalSince(realFullSince!) >= 0.6, finishedAt == nil {
                // progress(at:) 在视图渲染期间被调用，不能同步改 @Published；
                // 派到下一个 runloop 再收尾，避免「渲染中改状态」的警告/循环。
                DispatchQueue.main.async { [weak self] in self?.finish() }
            }
        }
        return min(Self.softCap, display)
    }

}

/// 按下反馈：把 isPressed 写回 phase，让胶囊底色和缩放跟手势一致。
struct ScanPressStyle: ButtonStyle {
    var phase: ScanPhase
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in phase.pressed = pressed }
    }
}

/// 「重新扫描」前面的点状加载圈：8 颗小圆点围成一圈。
///  · 空闲（active=false）：全部实心等亮，作为静态图标；
///  · 扫描中（active=true）：亮度依次递增并整体按传入角度变速旋转、按传入倍率
///    呼吸缩放（都由 ScanPhase 每帧推进），看起来像一圈点在追着亮点跑。
/// 颜色走 foregroundStyle 继承：空闲深色、被蓝条盖住那层白色。
struct DotSpinner: View {
    var degrees: Double
    var scale: Double
    var active: Bool
    private static let count = 8

    var body: some View {
        ZStack {
            ForEach(0..<Self.count, id: \.self) { i in
                Circle()
                    .frame(width: 2.6, height: 2.6)
                    .offset(y: -5.2)
                    .rotationEffect(.degrees(Double(i) * 360.0 / Double(Self.count)))
                    .opacity(active
                        ? 0.38 + 0.62 * (Double(i) / Double(Self.count - 1))
                        : 1)
            }
        }
        .frame(width: 14, height: 14)
        .scaleEffect(scale)
        .rotationEffect(.degrees(degrees))
    }
}

/// 底栏「重新扫描」胶囊 —— 最基本的进度条，且和菜单栏图标严格同步：
///  · 空闲：静止的点状加载圈 + 「重新扫描」，hover 底色变亮、按下底色再亮一点；
///  · 扫描中：checking=true（菜单在转）时蓝条从左平缓铺、数字跟着涨，
///    两者用同一个 p；加载圈固定位置、匀速自转，被蓝条盖住时由深转白；
///  · 完成：checking=false（菜单停）立刻补到 100%，短暂停留后淡出回空闲。
struct ScanCapsule: View {
    let checking: Bool
    /// service.progress：真实完成比例，只做结束兜底，不推动显示速度
    let real: CGFloat
    let width: CGFloat
    let hover: HoverBox
    let action: () -> Void

    // 必须是 @StateObject：用 @ObservedObject + 默认初始值的话，ContentView.body 每次
    // 因 results/progress/rows 变化重算时，这个子视图会被重建、phase 被换成 started=nil
    // 的新实例，进度条当场清零 —— 表现为「点了扫描却完全没有进度」。@StateObject 由
    // SwiftUI 稳定持有同一个实例，跨重建保住 started / finishedAt。
    @StateObject private var phase = ScanPhase()
    private static let height: CGFloat = 26

    var body: some View {
        TimelineView(.animation) { timeline in
            // 同一个 p 同时喂给蓝条、数字、遮罩，三者永远一致；clamp 防止越界
            let raw = phase.progress(at: timeline.date, checking: checking)
            let p = min(max(raw, 0), 1)
            let spin = phase.spinner(at: timeline.date)
            // 文字和蓝条、遮罩共用同一个 p：补满阶段 p 还在匀速走，
            // 数字就跟着涨；不能拿 finishedAt 当「已满」去写死 100%，
            // 否则结束信号一到、条还没走完，数字先蹦到 100%。
            let label = p > 0 ? "\(Int(p * 100))%" : L("重新扫描")

            Button {
                guard !checking else { return }
                action()
            } label: {
                ZStack(alignment: .leading) {
                    // 明确的状态底色：空闲淡、hover 亮、按下更亮
                    Capsule()
                        .fill(Color.primary.opacity(
                            phase.pressed ? 0.18 : (hover.on ? 0.12 : 0.06)))
                        .animation(.easeOut(duration: 0.10), value: hover.on)
                        .animation(.easeOut(duration: 0.08), value: phase.pressed)

                    // 蓝条 + 白色数字：收尾淡出时一起淡掉，回空闲是滑出去不是硬切。
                    ZStack(alignment: .leading) {
                        // 蓝条：画一条和按钮完全同尺寸的整条胶囊，再用左对齐的矩形
                        // 遮罩裁出左边 p 那一段。绝不「画一条宽度=p 的胶囊」——那样
                        // p 很小时宽度小于高度，胶囊会缩成一个圆顶出上下边框，右端
                        // 也跟着变圆，看起来就是蓝块超出按钮边框。整条胶囊 + 裁剪后，
                        // 右端始终是圆头、上下永远贴着按钮边，低百分比也不会冒出去。
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: width, height: Self.height)
                            .mask(alignment: .leading) {
                                GeometryReader { g in
                                    Rectangle()
                                        .frame(width: g.size.width * p, height: g.size.height)
                                }
                            }
                            .animation(nil, value: p)

                        capsuleContent(label: label, spin: spin)
                            .foregroundStyle(Color.white)
                            .mask(alignment: .leading) {
                                GeometryReader { g in
                                    Rectangle()
                                        .frame(width: g.size.width * p, height: g.size.height)
                                }
                            }
                    }
                    .opacity(phase.fadingOut ? 0 : 1)
                    .animation(.easeOut(duration: ScanPhase.doneFade), value: phase.fadingOut)

                    // 深色打底：淡出后露出的「重新扫描」文字，始终在
                    capsuleContent(label: label, spin: spin)
                        .foregroundStyle(Color.primary)
                }
                .frame(width: width, height: Self.height)
                .scaleEffect(phase.pressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.08), value: phase.pressed)
            }
            .buttonStyle(ScanPressStyle(phase: phase))
            .contentShape(Capsule())
            .frame(width: width, height: Self.height)
        }
        .onAppear { phase.update(checking: checking); phase.real = real }
        .onHover { hover.on = $0 }
        // 双参闭包（macOS 14 起单参那版弃用）：首次由上面的 onAppear 同步，
        // 这里只管后续变化，所以不需要 initial: true —— 跟原来的行为一模一样。
        .onChange(of: checking) { _, now in phase.update(checking: now) }
        .onChange(of: real) { _, now in phase.real = now }
        .modifier(ScanGlassCapsule())
    }

    @ViewBuilder
    private func capsuleContent(label: String, spin: (angle: Double, scale: Double)) -> some View {
        HStack(spacing: 5) {
            DotSpinner(degrees: spin.angle, scale: spin.scale, active: phase.started != nil)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                // 固定宽度的文字槽（够放 4 个汉字的「重新扫描」）：百分比和文字
                // 切换时整组宽度不变，加载圈钉在固定位置，不再被居中布局带着左右跳。
                .frame(width: 52, alignment: .center)
        }
        .frame(width: width, height: Self.height)
    }
}

/// 顶部页签：整条是系统的液态玻璃（glassEffect），悬停/选中胶囊是我们自绘的中性色
struct GlassTrack: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
    }
}

/// 两格在轨道里的位置，用偏好值从子视图传上来
struct TabFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 选中胶囊：位置和宽度直接作为 Shape 的 animatableData 插值。
/// 之前是 Capsule().frame().offset()——改宽高等于改布局，胶囊滑动的每一帧
/// 都要重新走一遍布局，压在液态玻璃上就掉帧。改成路径插值后只重画这一个形状。
struct PillRect: Shape {
    var rect: CGRect

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(rect.minX, rect.minY), .init(rect.width, rect.height)) }
        set {
            rect = CGRect(x: newValue.first.first, y: newValue.first.second,
                          width: newValue.second.first, height: newValue.second.second)
        }
    }

    func path(in bounds: CGRect) -> Path {
        Path(roundedRect: rect.offsetBy(dx: bounds.minX, dy: bounds.minY),
             cornerRadius: rect.height / 2, style: .continuous)
    }
}

/// 系统自己的不确定进度指示器（NSProgressIndicator 的 spinning 样式）。
/// 之前是想让箭头符号自己转：可箭头是方块状的字形，转起来按对角线扫，
/// 角尖必然扫出圆框；缩小字号又跟旁边的齿轮不一样大。转圈这件事交给系统，
/// 尺寸、转速、透明度（包括"降低动态效果"）都由它按自身设置来。
struct NativeSpinner: NSViewRepresentable {
    func makeNSView(context: Context) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        indicator.isDisplayedWhenStopped = false
        indicator.startAnimation(nil)
        return indicator
    }

    func updateNSView(_ indicator: NSProgressIndicator, context: Context) {}
}

/// 圆形玻璃按钮（刷新 / 设置齿轮用）：跟分段控件、搜索框同一套材质
/// 圆形按钮（底栏关于 / 设置 / 退出）：用系统的玻璃按钮样式，悬停明暗由系统给
struct GlassCircleButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// 胶囊按钮（扫描 / 返回）：用系统的玻璃按钮样式，悬停明暗由系统给
struct GlassCapsuleButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// 圆角玻璃卡片（「最近搜索」浮层用）：跟搜索框同一个材质，形状换成矩形圆角
struct GlassCard: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 12))
        } else {
            content
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
    }
}

/// 搜索态下「点这里不算点别处」的两块地方（窗口坐标）：搜索胶囊 + 最近搜索浮层。
/// 布局一变就由 WindowRectReporter 刷新，本地鼠标监听器读它。
/// 只存矩形、不发通知：它一变就重绘会把整条顶栏带进去。
final class SearchHitAreas {
    static let shared = SearchHitAreas()
    var bar: CGRect?
    var recent: CGRect?

    /// 边缘各自外扩一点：圆角那几像素、玻璃外沿的一点点误差不该判成「点别处」
    func contains(_ point: NSPoint) -> Bool {
        if let bar, bar.insetBy(dx: -3, dy: -3).contains(point) { return true }
        if let recent, recent.insetBy(dx: -3, dy: -3).contains(point) { return true }
        return false
    }
}

/// 一块区域的窗口坐标上报器：只量位置，不参与命中（hitTest 直接返回 nil）。
struct WindowRectReporter: NSViewRepresentable {
    let onChange: (CGRect?) -> Void

    final class Probe: NSView {
        var onChange: ((CGRect?) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        override func layout() {
            super.layout()
            report()
        }
        func report() {
            guard window != nil, superview != nil else { onChange?(nil); return }
            onChange?(convert(bounds, to: nil))
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
        probe.report()
    }
}

/// 搜索输入框包成 NSTextField，是为了两件 SwiftUI 做不到的事：
/// 1) placeholder 的字号——SwiftUI 的 TextField 会把「搜索」按系统 13 号画，跟左边 11.5 号的分段不一致；
/// 2) 中文输入法打字时，SwiftUI 的 binding 要等选字/回车才更新，自己画的占位文字就会一直压在拼音上面。
///    包成 AppKit 之后 placeholder 由系统管，一有字（包括还没上屏的拼音）就消失。
struct SearchField: NSViewRepresentable {
    let ui: UIState

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField
        var focusObserver: NSObjectProtocol?
        var setObserver: NSObjectProtocol?
        /// 点面板里别处就收起搜索态的监听器（只在输入框活着的时候挂着）
        private var mouseMonitor: Any?
        init(_ parent: SearchField) { self.parent = parent }

        /// 为什么用本地鼠标监听器，而不是在面板上垫一层透明手势：
        /// 面板里能点的地方五花八门（分段、行、行内按钮、底栏），垫一层手势会把
        /// 这些点击全吃掉，变成「点两下才生效」。监听器只看位置，不拦事件。
        func installMouseMonitor(for field: NSTextField) {
            guard mouseMonitor == nil else { return }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self, weak field] event in
                guard let self, let field, let window = field.window,
                      event.window === window          // 别的窗口（比如菜单弹层）不归这里管
                else { return event }
                let point = event.locationInWindow
                if SearchHitAreas.shared.contains(point) { return event }
                // 探针还没报上坐标（刚建出来的那一两帧）：退回用输入框自己的框，
                // 左右各放宽到整条胶囊（放大镜和清除钮都在里面）
                if SearchHitAreas.shared.bar == nil {
                    let fallback = field.convert(field.bounds, to: nil).insetBy(dx: -22, dy: -6)
                    if fallback.contains(point) { return event }
                }
                self.collapse(field)
                return event
            }
        }

        /// 收起搜索态。先摘第一响应者再改状态 —— 跟 Esc 那条路同一个坑：
        /// 直接让 SwiftUI 把输入框从视图树里摘掉的话，NSTextField 还处在编辑中，光标会飘。
        /// 不动 query：只是把输入框收起来，筛过的列表保持原样，搜索图标会染色提示。
        func collapse(_ field: NSTextField) {
            guard parent.ui.searchActive else { return }
            field.window?.makeFirstResponder(nil)
            parent.ui.searchActive = false
        }

        deinit {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            // 中文输入法还没上屏时，marked text 在 field editor 里，field.stringValue 还是空的；
            // 读编辑器的 string 才能跟着拼音实时过滤，而不是等回车。
            let editor = field.currentEditor() as? NSTextView
            parent.ui.query = editor?.string ?? field.stringValue
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.ui.searchActive = true
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            // 延一小会儿再收起「最近搜索」：单击是 按下→抬起 两段，
            // 第一下就已经结束编辑了，立刻收掉的话抬起的动作落在空处，那一行就点不中。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self else { return }
                let field = obj.object as? NSTextField
                if field?.currentEditor() == nil { self.parent.ui.searchActive = false }
            }
        }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy commandSelector: Selector) -> Bool {
            // 回车＝这次搜索告一段落，记进最近搜索；吃掉回车，别让系统响一声
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.ui.commitSearch(textView.string.isEmpty ? parent.ui.query : textView.string)
                return true
            }
            // Esc＝退出搜索态，退回顶栏那两颗按钮。
            // 先卸掉第一响应者再改状态：直接让 SwiftUI 把输入框从视图树里摘掉，
            // NSTextField 还处在编辑中，光标会飘到别的地方去。
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                control.window?.makeFirstResponder(nil)
                parent.ui.applySearch("")
                parent.ui.searchActive = false
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        // 收起时不清查筛选词：再点开搜索，框里得还是原来那个词（不然列表筛着、框却是空的）
        field.stringValue = ui.query
        field.font = .systemFont(ofSize: 11.5)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(
            string: L("搜索"),
            attributes: [.font: NSFont.systemFont(ofSize: 11.5),
                         .foregroundColor: NSColor.secondaryLabelColor]
        )
        field.delegate = context.coordinator
        // 点面板里别处 → 自动收起（见 Coordinator.installMouseMonitor）
        context.coordinator.installMouseMonitor(for: field)
        // ⌘F 聚焦：面板由 AppDelegate 弹出后发通知，这里接住并把光标放进搜索框
        context.coordinator.focusObserver = NotificationCenter.default.addObserver(
            forName: .updateRadarFocusSearch, object: nil, queue: .main
        ) { [weak field] _ in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        // 外部改写内容（清除按钮、点最近搜索里的一条）：连编辑器一起改，否则界面会两套字
        context.coordinator.setObserver = NotificationCenter.default.addObserver(
            forName: .updateRadarSetSearch, object: nil, queue: .main
        ) { [weak field] note in
            guard let field, let window = field.window else { return }
            let word = (note.object as? String) ?? ""
            field.stringValue = word
            window.makeFirstResponder(field)
            if let editor = field.currentEditor() as? NSTextView {
                editor.string = word
                editor.setSelectedRange(NSRange(location: word.count, length: 0))
            }
        }
        return field
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        if let token = coordinator.focusObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = coordinator.setObserver {
            NotificationCenter.default.removeObserver(token)
        }
        // 输入框没了，报告出来的两块区域作废，免得下一轮点到旧位置还算「在搜索区里」
        SearchHitAreas.shared.bar = nil
        SearchHitAreas.shared.recent = nil
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        // 只在外部真的改了内容时回写，别在用户打字（尤其拼音还没上屏）时去重置它
        if field.stringValue != ui.query, field.currentEditor() == nil {
            field.stringValue = ui.query
        }
    }
}

struct GlassSearchField: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
    }
}
