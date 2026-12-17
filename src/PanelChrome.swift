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
/// 关键：**只由 service.userScanning 启动** —— 只有用户主动扫描才走符号循环、菜单呼吸。
/// 检测一结束就收尾、菜单呼吸也立刻停（由 userScanning 直接驱动，不再等进度条补满）。
/// 后台静默检测不触发动画。
final class ScanPhase: ObservableObject {
    @Published var started: Date?
    @Published var finishedAt: Date?
    /// 收尾淡出：停留后置起，视图据此交叉淡出回空闲
    @Published var fadingOut = false
    @Published var pressed = false
    /// 真实检测进度（service.progress）。保留字段以兼容外部传值，不驱动显示。
    @Published var real: CGFloat = 0

    /// 收尾两段：短暂停留 → 交叉淡出（没有进度条，不再补满/拖时间）。
    static let doneHold: TimeInterval = 0.35
    static let doneFade: TimeInterval = 0.25
    /// 已经派了一次收尾，别重复派
    private var finishScheduled = false

    /// 液态聚合符号的循环相位：以 meltPeriod 为一圈，0→1 走一遍散开再聚拢。
    /// 收尾淡出时从冻结相位平滑收拢到最近的「单圆」相位（0 或 1），
    /// 让三圆并成一个的过程与淡出同步，不在某一帧硬切成单圆。
    private static let meltPeriod: TimeInterval = 3.9
    private var meltFrozen: Double = 0
    private var meltCollapseTo: Double = 0
    private var fadeStartedAt: Date?

    /// 本帧符号在聚散循环里的相位 0...1。
    func meltPhase(at now: Date) -> Double {
        // 淡出中：从冻结相位线性插值到单圆相位，0.25s 走完、正好和淡出一起结束。
        if fadingOut, let t0 = fadeStartedAt {
            let p = min(max(now.timeIntervalSince(t0) / Self.doneFade, 0), 1)
            return meltFrozen + (meltCollapseTo - meltFrozen) * p
        }
        guard let started else { return 0 }
        let e = max(0, now.timeIntervalSince(started))
        return (e / Self.meltPeriod).truncatingRemainder(dividingBy: 1)
    }

    /// checking 变化：true 开始、false 完成。跟菜单动画完全同一个源。
    func update(checking now: Bool) {
        if now, started == nil || finishedAt != nil {
            // 新一轮开始：清掉上一轮残留（含真实进度与匀速跟随状态）
            started = Date()
            finishedAt = nil
            real = 0
            finishScheduled = false
            meltFrozen = 0
            meltCollapseTo = 0
            fadeStartedAt = nil
        } else if !now, finishedAt == nil, started != nil {
            finish()
        }
    }

    /// 检测结束：短暂停留 → 交叉淡出 → 回空闲。没有进度条了，不再补满、不再拖时间；
    /// 菜单栏呼吸由 userScanning 直接驱动，检测一结束就停（见 main.swift）。
    /// gen 守卫：期间又开了新一轮就放弃这次收尾，不会把新轮状态清掉。
    private func finish() {
        guard finishedAt == nil else { return }
        finishScheduled = false
        finishedAt = Date()
        let gen = started
        // 符号在淡出开始时冻结在当前相位，别在淡出途中突然跳回去
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doneHold) { [weak self] in
            guard let self, self.started == gen, self.finishedAt != nil else { return }
            if let started = self.started {
                let e = max(0, Date().timeIntervalSince(started))
                let frozen = (e / Self.meltPeriod).truncatingRemainder(dividingBy: 1)
                self.meltFrozen = frozen
                // 就近收拢到单圆（相位 0 或 1 都是静止单圆），最多走半圈，
                // 不会为了走到某个端点而绕一整圈、在 0.25s 里闪一下散开。
                self.meltCollapseTo = frozen < 0.5 ? 0 : 1
                self.fadeStartedAt = Date()
            }
            self.fadingOut = true
        }
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.doneHold + Self.doneFade
        ) { [weak self] in
            guard let self, self.started == gen else { return }
            self.started = nil
            self.finishedAt = nil
            self.fadingOut = false
            self.meltFrozen = 0
            self.meltCollapseTo = 0
            self.fadeStartedAt = nil
            self.finishScheduled = false
        }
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

/// 底栏「重新扫描」胶囊 —— 不用进度条（假进度看着像卡），只靠符号和文字反馈：
///  · 空闲：静止的液态单圆 + 「重新扫描」，hover 底色变亮、按下底色再亮一点；
///  · 扫描中：checking=true（菜单在转）时符号做液态聚合循环 + 「扫描中」，
///    颜色跟随系统前景色（深色白、浅色黑）；检测结束就收尾，不铺条、不涨数字；
///  · 完成：短暂停留后交叉淡出回空闲（「重新扫描」+ 静止单圆）。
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
            // 不再画匀速铺满的假进度条（不跟真实进度、看着像卡）。扫描中只靠
            // 液态符号循环 + 「扫描中」文字表示在扫；检测一结束就收尾回空闲。
            let melt = phase.meltPhase(at: timeline.date)
            // 扫描中（含收尾停留）显示「扫描中」；淡出阶段和空闲显示「重新扫描」。
            let scanning = phase.started != nil && !phase.fadingOut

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

                    // 扫描态（淡出时淡掉）：液态符号循环 + 「扫描中」，颜色跟随系统
                    // 前景色（深色白、浅色黑），跟空闲态一致，浅色模式下也看得清。
                    // 淡出期间 melt 从冻结相位平滑收拢到单圆，与这层的淡出同步。
                    capsuleContent(label: L("扫描中"), melt: melt)
                        .foregroundStyle(Color.primary)
                        .opacity(scanning ? 1 : 0)
                        .animation(.easeOut(duration: ScanPhase.doneFade), value: scanning)

                    // 空闲态（深字）：内容恒为「重新扫描」+ 静止单圆，扫描期间全透明
                    // （不垫在底下参与交叉），淡出阶段才从 0 淡入。两层的符号在这一段
                    // 都朝单圆收拢、形状越来越接近，交叉时看不出切换。
                    capsuleContent(label: L("重新扫描"), melt: 0)
                        .foregroundStyle(Color.primary)
                        .opacity(scanning ? 0 : 1)
                        .animation(.easeOut(duration: ScanPhase.doneFade), value: scanning)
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
    private func capsuleContent(label: String, melt: Double) -> some View {
        HStack(spacing: 5) {
            MetaballSpinner(phase: CGFloat(melt), active: phase.started != nil)
                .frame(width: 20, height: 20)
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
