import AppKit
import SwiftUI

let warnAmber = Color.orange

extension Notification.Name {
    /// ⌘F：菜单栏点「搜索」后，让搜索框成为第一响应者
    static let updateRadarFocusSearch = Notification.Name("SentryFocusSearch")
    /// 从外面改写搜索框内容（点清除按钮、点最近搜索里的一条）。
    /// 必须走通知：NSTextField 正在编辑时，SwiftUI 的 binding 回写到不了编辑器里，
    /// 不清掉编辑器里的字，界面就会和 ui.query 对不上。
    static let updateRadarSetSearch = Notification.Name("SentrySetSearch")

    /// 点更新通知后传过来的 App id：列表翻到「可更新」并定位到那一行。
    static let urRevealRow = Notification.Name("URRevealRow")

    /// 扫描收尾开始/结束：菜单栏呼吸必须跟着进度条一起走完，
    /// 不能检测一结束就停——进度条还要匀速补满、停留、淡出好几秒。
    static let sentryScanTailBegin = Notification.Name("SentryScanTailBegin")
    static let sentryScanTailEnd = Notification.Name("SentryScanTailEnd")
}

/// 顶栏/分段控件/设置页这些「界面壳」的状态。
/// 单独拎成一只对象，是因为列表页用 @ObservedObject 盯着整个 UIState：
/// 任何 @Published 变化都会让两页上百行全部重新求值（实测一次 ~100ms）。
/// 切页签、聚焦搜索框都属于只看壳的事，
/// 放到这边就不会惊动列表了。UIState 里留了同名转发属性，调用方照旧写 ui.tab。
final class ChromeState: ObservableObject {
    @Published var tab: Int = 0
    /// 两格各自在轨道里的位置，用来让选中胶囊滑过去
    @Published var tabFrames: [Int: CGRect] = [:]
    /// 顶栏是不是搜索态：决定右侧显示输入框（而不是「排序 / 搜索」两颗按钮），
    /// 也决定要不要把「最近搜索」列出来。
    @Published var searchActive = false
    /// 面板当前显示的是设置页（点齿轮翻过去，点「返回」翻回来）
    @Published var showSettings = false
    /// 面板当前显示的是「关于」页（点「•••」翻过去，不弹独立窗口）
    @Published var showAbout = false
    /// 关于页是从设置页翻过来的：返回时回到设置页，而不是列表
    @Published var aboutFromSettings = false
}

/// 界面自身的小状态。用 ObservableObject 而不是 @State，因为这台机器只有
/// Command Line Tools，SwiftUI 的宏插件（@State 依赖它）不可用。
final class UIState: ObservableObject {
    /// 界面壳的状态（见 ChromeState 的注释）
    let chrome = ChromeState()
    /// 底栏「扫描」按钮的鼠标悬停状态（自绘玻璃按钮，明暗要自己给）
    let scanHover = HoverBox()
    /// 顶栏「排序 / 搜索」两颗按钮的悬停状态：玻璃垫在 Menu / Button 底下，
    /// 指针事件被上面那层吃掉，interactive 的悬停高亮不会亮，只能自己叠一层
    let sortHover = HoverBox()
    let searchHover = HoverBox()
    /// 「当前哪个页签」。真正的发布源在 chrome 里，列表页不受影响
    var tab: Int {
        get { chrome.tab }
        set { chrome.tab = newValue }
    }
    var tabFrames: [Int: CGRect] {
        get { chrome.tabFrames }
        set { chrome.tabFrames = newValue }
    }
    var searchActive: Bool {
        get { chrome.searchActive }
        set { chrome.searchActive = newValue }
    }
    var showSettings: Bool {
        get { chrome.showSettings }
        set { chrome.showSettings = newValue }
    }
    var showAbout: Bool {
        get { chrome.showAbout }
        set { chrome.showAbout = newValue }
    }
    var aboutFromSettings: Bool {
        get { chrome.aboutFromSettings }
        set { chrome.aboutFromSettings = newValue }
    }

    @Published var query: String = ""
    /// 全部页里每一组是不是收起来了（key -> 收起了没）
    @Published var collapsedGroups: [String: Bool] = [:]
    /// 哪几行展开了更新说明（左键点一下展开，再点收起）
    @Published var expanded: Set<String> = []
    /// 每一行一个独立的小对象：鼠标划过时只重绘那一行，不动整个列表
    let hovers = HoverStore()

    /// 刚点开的那一行：列表要把它滚进视野
    private(set) var lastToggled: String?
    /// 键盘（↑↓）选中的行；Return 打开它的下载页 / 在 Finder 中显示。
    /// 同时作为 List 的 selection 绑定，选中底色由系统画。
    @Published var keyRow: String?
    /// 每一行在列表可视区里的位置（不发布，只给键盘 ↑↓ 排序用）
    var rowFramesByTab: [Int: [String: CGRect]] = [:]

    /// 最近搜索过的关键词，最新的在前，最多 5 条
    @Published var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: recentKey) ?? []

    private static let recentKey = "recentSearches"
    private static let recentLimit = 5

    /// 回车时记一条。已经搜过的词再搜一次会挪到最前面，不重复占位。
    func commitSearch(_ raw: String) {
        let word = raw.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(word) != .orderedSame }
        list.insert(word, at: 0)
        recentSearches = Array(list.prefix(Self.recentLimit))
        UserDefaults.standard.set(recentSearches, forKey: Self.recentKey)
    }

    func clearRecentSearches() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    /// 用一条历史记录（或空串）改写搜索框，并让输入框继续拿着焦点
    func applySearch(_ word: String) {
        query = word
        NotificationCenter.default.post(name: .updateRadarSetSearch, object: word)
    }

    func toggleExpanded(_ id: String) {
        // 注意：这里必须整体赋值。对 @Published 的 Set 调 insert/remove 是原地改，
        // 不会经过 setter，也不会发通知，界面（和下面的 onChange）都不会动。
        let wasOpen = expanded.contains(id)
        expanded = wasOpen ? expanded.subtracting([id]) : expanded.union([id])
        lastToggled = id
    }
}

final class HoverBox: ObservableObject {
    @Published var on = false
}

/// 每行一个悬停开关：只重绘被悬停的那一行（文字转白、展开说明换色）。
/// 「高亮条停在哪一行」不放在这里：那是下面 AppKit 覆盖层的事（见 HoverBarView）。
final class HoverStore {
    private var boxes: [String: HoverBox] = [:]

    func box(for id: String) -> HoverBox {
        if let b = boxes[id] { return b }
        let b = HoverBox()
        boxes[id] = b
        return b
    }
}

// MARK: - 悬停高亮条

/// 行的锚点：一个空 NSView，只回答一个问题——这一行此刻在窗口里的哪儿。
/// 之前高亮条的位置是 SwiftUI 的 frame(in: .named("urList")) 报上来的，
/// List 背后的 NSTableView 滚动时，那份坐标既会滞后、也带一段内边距偏差，
/// 实测整条比行高出 8pt 多。窗口坐标没有这两个毛病：行被 AppKit 挪到哪，锚点就跟到哪。
final class RowAnchorView: NSView {
    var anchorKey: String = ""
    /// 这一行的悬停开关：高亮条找到这一行时顺便把文字转白
    var box: HoverBox?

    /// 别挡住行里的点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            RowAnchorStore.shared.remove(self)
        } else {
            RowAnchorStore.shared.add(self)
        }
    }
}

/// 还挂在屏幕上的行锚点（弱引用：行被 List 回收后自然消失）
final class RowAnchorStore {
    static let shared = RowAnchorStore()
    private let views = NSHashTable<RowAnchorView>.weakObjects()

    func add(_ view: RowAnchorView) { views.add(view) }
    func remove(_ view: RowAnchorView) { views.remove(view) }

    /// 鼠标（窗口坐标）压在哪一行上。key 的前缀是页号，把隐藏着的那一页的行挡掉。
    /// 用 objectEnumerator 而不是 allObjects：滚动时这函数每帧都跑，少分配一次数组
    func hit(at point: CGPoint, page: Int) -> RowAnchorView? {
        let prefix = "\(page)#"
        let e = views.objectEnumerator()
        while let view = e.nextObject() as? RowAnchorView {
            guard view.window != nil, view.anchorKey.hasPrefix(prefix) else { continue }
            if view.convert(view.bounds, to: nil).contains(point) { return view }
        }
        return nil
    }

    /// 当前页最底下的那一行（窗口坐标 y 最小）。收尾时蓝条滑到这里消失，
    /// 这样 app 少时快速划过所有行后，蓝条停在最下面一个上，不会卡在行间隙。
    func bottomRow(for page: Int) -> RowAnchorView? {
        let prefix = "\(page)#"
        let e = views.objectEnumerator()
        var best: RowAnchorView?
        var bestY = CGFloat.greatestFiniteMagnitude
        while let view = e.nextObject() as? RowAnchorView {
            guard view.window != nil, view.anchorKey.hasPrefix(prefix) else { continue }
            let r = view.convert(view.bounds, to: nil)
            guard !r.isNull, r.height > 2 else { continue }
            if r.minY < bestY { bestY = r.minY; best = view }
        }
        return best
    }
}

/// 把锚点挂进行里
struct RowAnchor: NSViewRepresentable {
    let anchorKey: String
    let box: HoverBox

    func makeNSView(context: Context) -> RowAnchorView {
        let view = RowAnchorView()
        view.anchorKey = anchorKey
        view.box = box
        return view
    }

    func updateNSView(_ view: RowAnchorView, context: Context) {
        // List 会复用行宿主：同一个锚点可能已经换成另一行了。
        // 旧行那份「悬停中」必须当场熄掉，否则它会一直白着，
        // 而蓝块早跟着指针滑到别处了 —— 看到的就是「文字白、没有蓝底」。
        if view.anchorKey != anchorKey, view.box?.on == true {
            view.box?.on = false
        }
        view.anchorKey = anchorKey
        view.box = box
    }
}

/// 高亮条本体：一块系统选中色，压在 List 底下（行的背景是透明的）。
/// 它自己盯着鼠标：每 1/60 秒在行锚点里找「哪个矩形包住了指针」。
/// 不用 SwiftUI 的 .onHover，是因为滚动时行从指针底下走过去不会再发悬停事件。
///
/// 滚动时行视图的坐标是滞后的，按它去追行只会得到「一帧一个行」的乱跳；
/// 所以滚动期间（含惯性）蓝块原地不动，滚动停下后再滑到指针下那一行。
///
/// 横向（左右滑出按钮）反过来：行在横移，蓝块必须全程跟着行内容走 ——
/// 不跟的话滑出来的按钮会被压在蓝块底下、行内容跑到框外面。用一根很硬的弹簧贴过去，
/// 把一帧 112pt 的跳变摊成 ~70ms 的位移，连续横滑时几乎看不出滞后。
/// 蓝块用纯色 layer 而非毛玻璃：横滑时每帧改 frame 不会触发 backdrop 重绘，
/// 才能既不掉帧、又不消失、又不冻住地跟着走。
final class HoverBarView: NSView {
    /// 真正那块蓝底。外层视图的 frame 归 SwiftUI 管（铺满整页），
    /// 这一块的 frame 由我们每帧自己摆——否则 SwiftUI 每次布局都会把它拉回整页
    // 纯色选中蓝：毛玻璃 NSVisualEffectView 每帧改 frame 会实时重绘 backdrop，
    // 横滑时跟系统滑按钮动画抢主线程 → 掉帧。纯色 layer 改 frame 只是合成，不重绘。
    private let block = NSView()
    private let page: Int
    private var timer: Timer?
    private var scrollMonitor: Any?
    /// 菜单（排序下拉 / 行右键）正在跟踪时，底层列表必须停手：
    /// 菜单是独立窗口，指针在菜单项上下移动时，坐标换算回来仍落在列表行上，
    /// 不挂起的话蓝条会跟着鼠标在底层乱跑（视频里那个 bug）。
    private var menuTracking = false
    private var menuObservers: [NSObjectProtocol] = []
    /// 正在显示（淡入淡出分别由 alphaValue 负责）
    private var shown = false
    /// 竖直方向的弹簧：位置 + 速度
    private var springY: CGFloat = 0
    private var velocityY: CGFloat = 0
    private var springTargetY: CGFloat = 0
    private var lastFrameTime: TimeInterval = 0
    /// 上一次收到滚轮（含惯性）的时刻：用它判断「现在是不是在滚」
    private var lastScrollTime: TimeInterval = 0
    /// 横滑（左右滑出按钮）的截止时刻。横滑和竖滚都是 scrollWheel 事件，
    /// 但两者要的东西正好相反：竖滚时蓝块必须冻住（行在换，跟着跑会跳），
    /// 横滑时蓝块必须跟着行走（行在横移）。所以按手势方向分开处理。
    private var horizontalUntil: TimeInterval = 0
    /// 上一帧行锚点给的 y：指针没动、它却在变，就说明是内容在滚
    private var lastTargetY: CGFloat = .nan
    /// 上一帧行锚点给的高度。高度是会突变的（点开/收起更新说明时行自己长高），
    /// 而 y 走的是弹簧 —— 两者不同步就会拼出一个「旧位置 + 新高度」的方块。
    private var lastHeight: CGFloat = 0
    /// 上一帧命中的是同一行吗。用来区分「点开说明（同一行在长高）」和
    /// 「滑到别的行（List 复用会产生一帧旧位置 + 新高度的错位锚点）」。
    private var lastAnchorKey: String = ""
    /// 蓝块的高度也走弹簧，跟 y 用同一组参数。
    /// 不这么做的话：普通行（~40pt）滑到展开说明的行（~86pt），高度那一帧就变成 86，
    /// 可 y 还留在上一行 —— 方块往上/下冒出去一截，看着就是「预选框跳了一下」。
    /// y 和高度一起插值，才是整块从一个矩形滑到另一个矩形。
    private var springH: CGFloat = 0
    private var velocityH: CGFloat = 0
    private var springTargetH: CGFloat = 0
    /// 蓝块的横向位置 + 宽度。它俩也跟行内容走，但走的是「硬弹簧」而不是瞬移：
    /// 行被左/右滑开时，锚点会从 14/336 一帧跳到 126/238（滑出按钮的那段被裁掉了），
    /// 直接赋值看着就是「预选框啪地跳一下」；用一根很硬的弹簧滑过去，
    /// 连续横滑时几乎看不出滞后，跳跃也被摊成 70ms 的位移。
    /// 横滑进行中（有连续的横滑事件）则直接赋值 —— 那会儿是手指在拖，滞后就是错位。
    private var springX: CGFloat = .nan
    private var velocityX: CGFloat = 0
    private var springW: CGFloat = .nan
    private var velocityW: CGFloat = 0
    /// 抓不到行的起始时刻：行间隙、组标题、滚动中行视图正在换，都先按原样停一会儿
    private var missingSince: TimeInterval = 0
    /// 收尾中：指针离开行后，蓝条正滑到「这一页最下面那一行」再淡出。
    /// 直接 dismiss 会在弹簧还没追上时原地淡出，恰好卡在两行之间 —— 就是用户看到的怪异感。
    private var closing = false
    private var closingSince: TimeInterval = 0
    /// 上一帧指针在窗口里的位置：用来区分「指针移动」和「内容在滚」
    private var lastPoint: CGPoint?
    /// 指针速度（pt/s，EMA 平滑）：快速划过时蓝条瞬时贴住当前行，划过所有 app 不滞后；
    /// 慢速仍走弹簧，保持顺滑。单帧抖动不算速度（只认连续两帧、非卡顿的间隔）。
    private var pointerSpeed: CGFloat = 0
    private var lastPointTime: TimeInterval = 0
    /// 上一帧是不是在滚动：用来抓「滚动刚停」的那一瞬间
    private var wasScrolling = false
    /// 在这个时刻之前，对齐一律走快速贴合（滚动刚停的收尾）
    private var quickUntil: TimeInterval = 0
    private weak var hovered: RowAnchorView?
    /// 最后点亮的那一份文字状态。不能只靠 hovered 记：行宿主会被 List 复用，
    /// 同一个锚点换了行之后，旧的那份还亮着，得由这里负责熄掉。
    private weak var litBox: HoverBox?

    init(page: Int) {
        self.page = page
        super.init(frame: .zero)
        // 系统选中蓝，观感接近原来的 .selection 毛玻璃；纯色不触发 backdrop 重绘。
        // 用 CAShapeLayer 而不是 cornerRadius：横滑后蓝底一端会被推到面板最右，
        // 贴边那侧若还是圆弧就会顶着面板边缘露出来；改成贴边走直角、其余保留圆角。
        block.wantsLayer = true
        let shape = CAShapeLayer()
        shape.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        shape.lineWidth = 0
        block.layer = shape
        block.autoresizingMask = []
        block.alphaValue = 0
        block.isHidden = true
        addSubview(block)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 别挡住行里的点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        } else {
            startTimer()
        }
    }

    /// 页被拆掉 / 被隐藏时收尾
    func stop() {
        stopTimer()
        shown = false
        missingSince = 0
        closing = false
        block.alphaValue = 0
        block.isHidden = true
        clearHover()
    }

    /// 把点亮的那一行熄掉。
    /// hover.on 只负责文字颜色，蓝底是这块 AppKit 视图自己画的：
    /// 只要有一条路径漏了复位，界面上就会剩下一行「白字、没有蓝底」。
    private func clearHover() {
        if litBox?.on == true { litBox?.on = false }
        litBox = nil
        hovered = nil
    }

    /// 自己这一层到窗口之间有没有被隐藏 / 透明掉。
    /// 两个页签的列表是常驻的（见 PageClipView），隐藏的那一页只是 alphaValue = 0：
    /// 它的行锚点照样躺在窗口坐标上，Tick 会误判成「指针压在这一行」，
    /// 于是把文字点亮，蓝块却画在透明的页里 —— 当前页看着就是「某一行莫名白字」。
    /// 面板 orderOut 之后同理：窗口不可见，继续 Tick 只会留下脏状态。
    private var effectivelyVisible: Bool {
        var v: NSView? = self
        while let cur = v {
            if cur.isHidden || cur.alphaValue < 0.01 { return false }
            v = cur.superview
        }
        return true
    }

    /// 不可见时收干净，但**不停 Timer**：页面重新显示时没有别的东西会把 Timer 叫起来。
    private func suspend() {
        clearHover()
        guard shown || !block.isHidden else { return }
        shown = false
        missingSince = 0
        closing = false
        block.alphaValue = 0
        block.isHidden = true
        velocityY = 0
        velocityH = 0
        velocityX = 0
        velocityW = 0
        lastPoint = nil
        lastTargetY = .nan
        lastHeight = 0
        lastAnchorKey = ""
        wasScrolling = false
    }

    // MARK: 跟随

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        // .common：滚轮滚动、菜单跟踪时也要照常跑
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // 滚轮（含惯性）只用来判断「现在在滚」，方向、速度都不需要：
        // 滚动期间蓝块就停在原地，等滚完了再归位
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.noteScroll(event)
            return event
        }

        // 菜单（排序下拉、行右键）跟踪期间挂起跟随：菜单是独立窗口，
        // 指针在菜单项上下移动时坐标仍落在列表行上，不挂起蓝条就跟着在底层乱跑。
        // 系统菜单和 SwiftUI Menu 都会发这两个通知，进程内 NotificationCenter 即可。
        menuObservers = [
            NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.menuTracking = true
                self.dismiss()   // 收起蓝条、熄掉文字高亮，菜单期间底层保持干净
            },
            NotificationCenter.default.addObserver(
                forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.menuTracking = false
                // 指针可能已经不在菜单打开前那一行了：清掉上一帧位置，
                // 让下一帧按新位置重新贴合，而不是把旧坐标当基准慢慢滑过去
                self.lastPoint = nil
            }
        ]
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        for observer in menuObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        menuObservers.removeAll()
        menuTracking = false
    }

    private func noteScroll(_ event: NSEvent) {
        guard let window else { return }
        // 惯性滚动的 event.window 可能不是我们这扇窗，所以只按指针位置判断
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastScrollTime = now
        // 横向为主（系统左右滑出按钮靠的就是这种连续横向滚动）：
        // 记一个截止时刻，这期间不许冻住，否则蓝块会停在滑动前的位置，松手才"啪"地跳过去
        if ScrollGestureAxis.isHorizontal(deltaX: event.scrollingDeltaX,
                                         deltaY: event.scrollingDeltaY) {
            // 0.5s 足够盖住惯性尾巴和松手回弹；每来一个事件都会往后推
            horizontalUntil = now + 0.5
        }
    }

    private func tick() {
        // 窗口不可见（面板被 orderOut）、自己所在的那一层被藏起来（另一个页签）、
        // 或者还没布局出尺寸：一帧都不该干活，而且要把已点亮的行熄掉。
        guard let window, window.isVisible, bounds.width > 1, effectivelyVisible else {
            suspend()
            return
        }
        // 菜单跟踪期间完全停手：蓝条已在 didBeginTracking 时收起，
        // 这里不再读鼠标、不再找行、不再点亮文字，底层列表保持静止。
        guard !menuTracking else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // dt 卡上限：偶尔卡一帧也不会让弹簧冲出去
        let dt = min(max(now - lastFrameTime, 1.0 / 240.0), 0.05)
        lastFrameTime = now

        // 竖滚中：蓝块原地冻住，这一帧不去找行、不动画、也不碰 SwiftUI。
        // 滚动是主线程最忙的时候（列表还在换行），每帧省一次全锚点遍历和行高亮切换。
        // 横滑例外：那是在滑开行、行本身在横移，冻住就停在旧行不跟随（见 horizontalUntil）。
        if shown, now - lastScrollTime < 0.15, now >= horizontalUntil {
            freeze()
            return
        }

        let inWindow = window.mouseLocationOutsideOfEventStream
        let point = convert(inWindow, from: nil)
        // 阈值放得很小：鼠标慢慢挪也算「动了」，不然慢速划过时会变成瞬移，一快一慢
        let pointerMoved = lastPoint.map { hypot(point.x - $0.x, point.y - $0.y) > 0.1 } ?? true
        // EMA 平滑速度：单帧抖动 / 卡帧不误判成快速甩动
        if let prev = lastPoint, lastPointTime > 0 {
            let elapsed = now - lastPointTime
            if elapsed > 0, elapsed < 0.12 {
                let instant = hypot(point.x - prev.x, point.y - prev.y) / elapsed
                pointerSpeed = pointerSpeed * 0.55 + instant * 0.45
            }
        }
        lastPoint = point
        lastPointTime = now

        // 指针离开整页：这才是真的离开
        guard bounds.contains(point) else {
            dismiss()
            return
        }

        // 横滑中行会被推开（右边滑出按钮 → 行内容整体右移，锚点从 14 缩到 126），
        // 这时指针脚下可能「暂时没有行了」—— 但用户明明还在这一行上滑。
        // 这期间认住原来那一行，别让蓝块在滑到一半时淡出。
        let swipingNow = now < horizontalUntil || now - lastScrollTime < 0.15
        var target: RowAnchorView? = RowAnchorStore.shared.hit(at: inWindow, page: page)
        if target == nil, swipingNow, let held = hovered, held.window != nil {
            target = held
        }

        guard let hit = target else {
            // 还在页里却没压到行：行间隙、组标题、滚动中行视图正在换，或 app 少时下方那片空白。
            // 进入收尾：蓝条滑到本页最下面那一行，整块盖住它再淡出（app 少时一路划过所有行、
            // 停在最下面一个消失）。滚动换行给足宽限防闪断；快速冲出空白则跳过宽限直接收尾。
            guard shown else { dismiss(); return }
            if missingSince == 0 { missingSince = now }
            let fastOut = pointerSpeed > 1800 && now - lastScrollTime > 0.4 && now - missingSince > 0.03
            let grace: TimeInterval = now - lastScrollTime < 0.4 ? 0.35 : (fastOut ? 0 : 0.10)
            if now - missingSince < grace { return }
            if !closing {
                closing = true
                closingSince = now
                // 收尾目标 = 本页最底行；拿不到就退回到最后命中行的位置
                if let bottom = RowAnchorStore.shared.bottomRow(for: page) {
                    let r = convert(bottom.convert(bottom.bounds, to: nil), from: nil)
                        .insetBy(dx: 0, dy: 1)
                        .intersection(bounds)
                    if !r.isNull, r.width > 2, r.height > 2 {
                        springTargetY = r.minY
                        springTargetH = r.height
                    }
                }
            }
            advanceClose(dt: dt, now: now)
            return
        }
        missingSince = 0
        closing = false

        let rect = convert(hit.convert(hit.bounds, to: nil), from: nil)
            .insetBy(dx: 0, dy: 1)
            .intersection(bounds)
        // 几何不成立时不能先点亮文字：那正是「白字、没有蓝底」的另一种来源
        //（行被面板边缘裁掉、只剩一条窄缝时就会走到这里）。
        guard !rect.isNull, rect.width > 2, rect.height > 2 else { return }
        setHovered(hit)

        if !shown {
            shown = true
            wasScrolling = false
            springY = rect.minY
            velocityY = 0
            springTargetY = rect.minY
            lastTargetY = rect.minY
            lastHeight = rect.height
            springH = rect.height
            velocityH = 0
            springTargetH = rect.height
            springX = rect.minX
            springW = rect.width
            velocityX = 0
            velocityW = 0
            block.isHidden = false
            layoutBlock()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.10
                self.block.animator().alphaValue = 1
            }
            return
        }

        // 行高突变分两种，处理方式必须不同：
        //  1) 点开/收起说明：同一行，y 没动，只是行自己长高/变矮 → y 和高度都原地贴合，
        //     不贴合的话蓝框会拖着弹簧慢慢追，看着就是「点简介时预选框跳一下」。
        //  2) 滑到别的行：y 会变，而且 List 复用行宿主时还会给一帧
        //     「旧位置 + 新高度」的错位锚点 → 绝不 snap y，一律走弹簧，
        //     不然那一帧的错位置会把蓝框钉到上一行（滑动时往上跳）。
        let heightJump = abs(rect.height - lastHeight) > 1
        let sameRow = hit.anchorKey == lastAnchorKey
        let ySteady = lastTargetY.isFinite && abs(rect.minY - lastTargetY) < 6
        lastHeight = rect.height
        lastAnchorKey = hit.anchorKey
        if heightJump, sameRow, ySteady {
            springY = rect.minY
            velocityY = 0
            springTargetY = rect.minY
            lastTargetY = rect.minY
            springH = rect.height
            velocityH = 0
            springTargetH = rect.height
            wasScrolling = false
        }

        let scrolling = (!pointerMoved && lastTargetY.isFinite && abs(rect.minY - lastTargetY) > 0.05)
            || now - lastScrollTime < 0.15
        lastTargetY = rect.minY
        if pointerMoved {
            // 指针自己在动。慢速走弹簧（手感最顺滑）；快速时直接贴住当前命中行 ——
            // 弹簧在快速划动时追不上、蓝条落后一两行，看着就是「卡」。
            wasScrolling = false
            springTargetY = rect.minY
            springTargetH = rect.height
            if pointerSpeed > 1800 {
                springY = rect.minY
                velocityY = 0
                springH = rect.height
                velocityH = 0
            } else {
                let omega: CGFloat = 19
                let zeta: CGFloat = 0.82
                velocityY += (omega * omega * (springTargetY - springY) - 2 * zeta * omega * velocityY) * dt
                springY += velocityY * dt
                if abs(springTargetY - springY) < 0.2, abs(velocityY) < 4 {
                    springY = springTargetY
                    velocityY = 0
                }
                // 高度跟着 y 用同一根弹簧：滑进/滑出展开行时整块一起长/缩，
                // 不再出现「y 还在上一行、高度已经是新行的」那种往上冒的方块
                velocityH += (omega * omega * (springTargetH - springH) - 2 * zeta * omega * velocityH) * dt
                springH += velocityH * dt
                if abs(springTargetH - springH) < 0.2, abs(velocityH) < 4 {
                    springH = springTargetH
                    velocityH = 0
                }
            }
        } else if scrolling {
            // 正在滚（含惯性）：原地冻住。跟着行跑必然要在换行时跳一整行，滚得越快跳得越密
            wasScrolling = true
            velocityY = 0
            springTargetY = springY
            velocityH = 0
            springTargetH = springH
        } else {
            if wasScrolling {
                wasScrolling = false
                // 滚停之后行锚点可能还会修正一两像素，这期间也走快速贴合，别留尾巴
                quickUntil = now + 0.4
            }
            springTargetY = rect.minY
            springTargetH = rect.height
            if now < quickUntil {
                approach(dt: dt)
            } else {
                let omega: CGFloat = 24
                let zeta: CGFloat = 1.0
                velocityY += (omega * omega * (springTargetY - springY) - 2 * zeta * omega * velocityY) * dt
                springY += velocityY * dt
                if abs(springTargetY - springY) < 0.2, abs(velocityY) < 4 {
                    springY = springTargetY
                    velocityY = 0
                }
                velocityH += (omega * omega * (springTargetH - springH) - 2 * zeta * omega * velocityH) * dt
                springH += velocityH * dt
                if abs(springTargetH - springH) < 0.2, abs(velocityH) < 4 {
                    springH = springTargetH
                    velocityH = 0
                }
            }
        }
        // 横滑进行中直接跟手（拖拽不能有滞后），其余走硬弹簧摊平一帧的跳变。
        advanceHorizontal(dt: dt, targetX: rect.minX, targetW: rect.width,
                          direct: now < horizontalUntil)
        layoutBlock()
    }

    /// 摆蓝底：贴到面板边缘的那一侧切直角，其余保留圆角。
    /// 横滑时行会被推到面板右边、右缘正好压在面板边界上，那里再来一段圆弧
    /// 就成了「半截药丸贴在墙上」，看着像溢出；未贴边的左端维持圆角不变。
    private func layoutBlock() {
        let w = springW, h = springH
        let radius: CGFloat = 12
        // 行右缘被面板裁到 bounds.maxX → 右端贴边；同理左端。
        // 左右各自上下两角用同一半径，所以不必操心 backing layer 的 y 轴朝向。
        let rightFlush = springX + w >= bounds.maxX - 0.5
        let leftFlush = springX <= bounds.minX + 0.5
        let leftR: CGFloat = leftFlush ? 0 : radius
        let rightR: CGFloat = rightFlush ? 0 : radius

        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: leftR))
        p.addLine(to: CGPoint(x: 0, y: h - leftR))
        if leftR > 0 {
            p.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: leftR, y: h), radius: leftR)
        } else {
            p.addLine(to: CGPoint(x: 0, y: h))
        }
        p.addLine(to: CGPoint(x: w - rightR, y: h))
        if rightR > 0 {
            p.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w, y: h - rightR), radius: rightR)
        } else {
            p.addLine(to: CGPoint(x: w, y: h))
        }
        p.addLine(to: CGPoint(x: w, y: rightR))
        if rightR > 0 {
            p.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w - rightR, y: 0), radius: rightR)
        } else {
            p.addLine(to: CGPoint(x: w, y: 0))
        }
        p.addLine(to: CGPoint(x: leftR, y: 0))
        if leftR > 0 {
            p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: 0, y: leftR), radius: leftR)
        } else {
            p.addLine(to: CGPoint(x: 0, y: 0))
        }
        p.closeSubpath()

        block.frame = CGRect(x: springX, y: springY, width: w, height: h)
        (block.layer as? CAShapeLayer)?.path = p
    }

    /// 横向跟随：行锚点的 x/w 变了（横滑出按钮、页面级横移、行宽变化）就贴过去。
    /// 横滑进行中（有连续横滑事件）直接赋值 —— 那会儿是手指在拖，滞后就是错位；
    /// 其余时候走一根很硬的弹簧，把一帧 112pt 的跳变摊成 ~70ms 位移，看着是滑过去。
    private func advanceHorizontal(dt: TimeInterval, targetX: CGFloat, targetW: CGFloat, direct: Bool) {
        if !springX.isFinite || direct {
            springX = targetX
            springW = targetW
            velocityX = 0
            velocityW = 0
            return
        }
        let omega: CGFloat = 42
        let zeta: CGFloat = 1.0
        velocityX += (omega * omega * (targetX - springX) - 2 * zeta * omega * velocityX) * dt
        springX += velocityX * dt
        velocityW += (omega * omega * (targetW - springW) - 2 * zeta * omega * velocityW) * dt
        springW += velocityW * dt
        if abs(targetX - springX) < 0.2, abs(velocityX) < 2 {
            springX = targetX
            velocityX = 0
        }
        if abs(targetW - springW) < 0.2, abs(velocityW) < 2 {
            springW = targetW
            velocityW = 0
        }
    }

    /// 冻住蓝底：速度归零、目标设为当前值，这一帧 frame 一动不动。
    /// 只用于竖滚（行在换、跟着跑会一帧跳一行）；横滑要跟随，不走这里。
    private func freeze() {
        velocityY = 0
        velocityH = 0
        velocityX = 0
        velocityW = 0
        springTargetY = springY
        springTargetH = springH
    }

    /// 停滚后立刻贴合：指数收敛，约 4 帧（~70ms）到位。
    /// 肉眼看到的是「已经在那儿了」，而不是「又滑了半行」。
    private func approach(dt: TimeInterval) {
        let k = CGFloat(1 - exp(-dt / 0.012))
        springY += (springTargetY - springY) * k
        velocityY = 0
        if abs(springTargetY - springY) < 0.4 { springY = springTargetY }
        springH += (springTargetH - springH) * k
        velocityH = 0
        if abs(springTargetH - springH) < 0.4 { springH = springTargetH }
    }

    private func setHovered(_ view: RowAnchorView) {
        let box = view.box
        // 不能只比 view 的身份：List 复用行宿主时，同一个锚点的 box 会被换成另一行的。
        // 只比身份就会「认为已经点亮过了」而直接 return，结果新行不亮、旧行一直亮着。
        guard hovered !== view || litBox !== box else { return }
        hovered = view
        if litBox !== box {
            litBox?.on = false
            litBox = box
        }
        if box?.on != true { box?.on = true }
    }

    /// 收尾：指针离开行后，蓝条平滑滑到「本页最下面那一行」再淡出。
    /// 用快速贴合（指数收敛 ~70ms）而不是跟随那根软弹簧：不瞬移、不跳，
    /// 但几帧就到位，app 少时一路划过所有行后会稳稳停在最下面一个上消失。
    private func advanceClose(dt: TimeInterval, now: TimeInterval) {
        approach(dt: dt)
        layoutBlock()
        // 到位即淡出；0.4s 兜底，防止极端情况下迟迟不到位、蓝条赖着不走
        let settled = springY == springTargetY && springH == springTargetH
        if settled || now - closingSince > 0.4 { dismiss() }
    }

    private func dismiss() {
        clearHover()
        closing = false
        velocityY = 0
        velocityH = 0
        lastTargetY = .nan
        lastHeight = 0
        lastAnchorKey = ""
        velocityX = 0
        velocityW = 0
        missingSince = 0
        wasScrolling = false
        guard shown else { return }
        shown = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            self.block.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.shown else { return }
            self.block.isHidden = true
        })
    }
}

private struct HoverBarOverlay: NSViewRepresentable {
    let page: Int

    func makeNSView(context: Context) -> HoverBarView {
        HoverBarView(page: page)
    }

    func updateNSView(_ view: HoverBarView, context: Context) {}

    static func dismantleNSView(_ view: HoverBarView, coordinator: ()) {
        view.stop()
    }
}

/// 「全部」页的一组
private struct RowGroup {
    let key: String
    let title: String
    let rows: [AppRow]
}

/// 按当前排序方式取比较函数。三个选项各按各的依据：
/// - 名称：localizedStandardCompare，中文按拼音，跟访达里看到的一致
/// - 最近使用：Spotlight 的 kMDItemLastUsedDate，最近开过的在前
/// - 安装时间：.app 的创建时间，最近装的在前
private func sorter(_ mode: SortMode) -> (AppRow, AppRow) -> Bool {
    switch mode {
    case .name:
        return { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    case .recent:
        return { a, b in
            // 从没启动过、或 Spotlight 没索引到的没有时间，统一排最后；时间相同再按名字
            let x = a.app.lastUsedAt ?? .distantPast
            let y = b.app.lastUsedAt ?? .distantPast
            if x == y { return a.app.name.localizedStandardCompare(b.app.name) == .orderedAscending }
            return x > y
        }
    case .installed:
        return { a, b in
            // 从别处拷来的包没有创建时间，统一排最后；时间相同再按名字，顺序才稳定
            let x = a.app.installedAt ?? .distantPast
            let y = b.app.installedAt ?? .distantPast
            if x == y { return a.app.name.localizedStandardCompare(b.app.name) == .orderedAscending }
            return x > y
        }
    }
}

/// 「可更新」页的行：只列有新版本的，按当前排序方式排
@MainActor
private func computeVisibleRows(_ service: UpdateService, _ ui: UIState) -> [AppRow] {
    service.rows
        .filter { !service.settings.ignored.contains($0.id) && $0.isUpdate }
        // 搜索词也要筛这一页：以前只有「其他」页筛，在「可更新」里打字列表纹丝不动，
        // 看着就像搜索坏了（搜索框是两个页签共用的）
        .filter { ui.query.isEmpty || $0.app.name.localizedCaseInsensitiveContains(ui.query) }
        .sorted(by: sorter(service.settings.sort))
}

/// 顺序照用户要的：可更新 → 已是最新 → 无检测源 → 检测失败（放最后）→ 已忽略
@MainActor
private func computeRowGroups(_ service: UpdateService, _ ui: UIState) -> [RowGroup] {
    let ignoredIds = Set(service.settings.ignored)
    var base = service.rows
    if service.settings.hideUnknownEnabled {
        base = base.filter { $0.hasSource || ignoredIds.contains($0.id) }
    }
    if service.settings.hideFailedEnabled {
        base = base.filter { $0.status != .failed || ignoredIds.contains($0.id) }
    }
    if !ui.query.isEmpty {
        base = base.filter { $0.app.name.localizedCaseInsensitiveContains(ui.query) }
    }
    let order = sorter(service.settings.sort)
    let ignored = base.filter { ignoredIds.contains($0.id) }.sorted(by: order)
    let live = base.filter { !ignoredIds.contains($0.id) }
    var groups = [
        RowGroup(key: "update", title: L("可更新"), rows: live.filter { $0.status == .updateAvailable }.sorted(by: order)),
        RowGroup(key: "latest", title: L("已是最新"), rows: live.filter { $0.status == .upToDate }.sorted(by: order)),
        RowGroup(key: "unknown", title: L("无检测源"), rows: live.filter { $0.status == .unknown }.sorted(by: order)),
        RowGroup(key: "failed", title: L("检测失败"), rows: live.filter { $0.status == .failed }.sorted(by: order)),
        RowGroup(key: "ignored", title: L("已忽略"), rows: ignored),
    ]
    // 这一页叫「其他」，平时就不列有更新的 App（它们在上一个页签里）；
    // 但当用户在搜索时得能搜到全部，不然"搜不到"会被当成软件坏了。
    if ui.query.isEmpty { groups.removeAll { $0.key == "update" } }
    return groups.filter { !$0.rows.isEmpty }
}

struct ContentView: View {
    @ObservedObject var service: UpdateService
    @ObservedObject var ui: UIState
    /// 设置页要显示本软件的版本和自更新状态
    @ObservedObject var updater: SelfUpdater
    /// 界面壳的状态（顶栏、分段控件、设置页）。列表页不看它，切页签才不惊动列表
    @ObservedObject private var chrome: ChromeState
    /// 底栏「⏻」：退出
    var onQuit: () -> Void = {}

    init(service: UpdateService, ui: UIState, updater: SelfUpdater,
         onQuit: @escaping () -> Void = {}) {
        _service = ObservedObject(wrappedValue: service)
        _ui = ObservedObject(wrappedValue: ui)
        _updater = ObservedObject(wrappedValue: updater)
        _chrome = ObservedObject(wrappedValue: ui.chrome)
        self.onQuit = onQuit
    }

    private var visibleRows: [AppRow] { computeVisibleRows(service, ui) }
    private var rowGroups: [RowGroup] { computeRowGroups(service, ui) }

    var body: some View {
        // 顶部条和底栏不再作为"占位"排在列表上下，而是挂成列表的安全区内嵌：
        // 行能从条底下穿过去，条自己那层 ultraThinMaterial 把穿过的那几行糊掉，
        // 再叠上 macOS 26 的滚动边缘效果，滑到边上的内容就有一段渐隐，这就是透视感。
        // 老系统没有那条系统 API，纯靠材质兜底，效果弱一点但不会破。
        // 设置不再是独立窗口：点齿轮后内容横向翻过去，点「返回」再翻回列表。
        ZStack {
            // 列表不再用 if/else 换进换出：从设置页点「返回」时如果重新搭 listPage，
            // 两个 PageHost 里的 NSHostingView 都要从头排一遍，采样实测 144ms，就是那个卡顿。
            // 让它一直挂在树上，只用透明度做进出场，页面的显示列表始终是热的。
            listPage
                .opacity(ui.showSettings || ui.showAbout ? 0 : 1)
                // 不要位移：之前列表整体左移 24pt 淡出，底栏那颗齿轮会跟着往左跳一下。
                // 只做淡入淡出，按钮原地不动。
                // 透明时也别接活：设置页没有整块底色，点在空白处不该落到下面的列表行上
                .allowsHitTesting(!ui.showSettings && !ui.showAbout)
                // 进/出用不同节奏：点齿轮进设置页时列表（连同底栏那排按钮）要立刻收掉，
                // 否则设置页是透明地滑过来的，旧底栏会在原地多停一拍才被盖住，看着像没收干净。
                .animation(ui.showSettings || ui.showAbout ? .easeIn(duration: 0.08) : .snappy(duration: 0.26),
                           value: ui.showSettings || ui.showAbout)

            if ui.showSettings {
                settingsPage
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            }
            if ui.showAbout {
                aboutPage
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            }
        }
        .frame(width: PanelMetrics.width, height: PanelMetrics.height)
        .clipped()
        .animation(.snappy(duration: 0.26), value: ui.showSettings)
        .animation(.snappy(duration: 0.26), value: ui.showAbout)
        // 图标先在后台暖进缓存：列表里是现取的，第一次切到「其他」页要在主线程上
        // 依次光栅化近百个图标，点一下能卡半秒
        .onChange(of: service.rows.count) {
            IconCache.shared.preload(service.rows.map { $0.app.path })
        }
        // 不铺不透明底色：让 NSPopover 自己的液态玻璃材质透过来
    }

    private var listPage: some View {
        // 顶栏/底栏改成悬浮覆盖在列表上：列表铺满整个面板，内容能从两栏背后滚过去。
        // 以前用 safeAreaInset 把列表挤在两栏之间，每页的 PageClipView 又裁在栏底，
        // 滚上来的行被直接切平（半截图标就贴在栏下），系统边缘渐隐根本没机会生效。
        // 改成 overlay 后栏只占自己的高度、不挤列表；首行靠 List 里的顶部留白让位，
        // 一滚起来留白跟着走，行就从毛玻璃背后穿过、被背板糊掉、渐隐进栏里。
        list
            // 先把边缘虚化铺在列表上、再让按钮落在它上面：越靠面板顶/底，穿过去的
            // 行被糊得越实，往里走逐渐恢复清晰。只靠 ScrollEdgeBlur 时渐变贴着列表
            // 真正的上下边界（被栏盖住），看着就是内容很清楚地从按钮背后穿过去。
            .overlay(alignment: .top) {
                EdgeBlurStrip(edge: .top)
                    .frame(height: Self.topInset + 14)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                EdgeBlurStrip(edge: .bottom)
                    .frame(height: Self.bottomInset + 12)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) { topBar }
            .overlay(alignment: .bottom) { footer }
    }

    // MARK: - 设置页

    private var settingsPage: some View {
        // 设置页不用「内容从底栏底下穿过去」那套：这里行比较密，穿过去会糊成一团。
        // 直接把滚动区和底栏分成上下两块，内容滚到底就停在底栏上方。
        VStack(spacing: 0) {
            ScrollView {
                PanelSettingsView(service: service)
            }
            .scrollIndicators(.never)
            .modifier(ScrollEdgeBlur())

            settingsFooter
        }
    }

    /// 设置页的底栏：返回 · 关于 · 退出。
    /// 返回用文字胶囊，右边圆钮仍然交给系统玻璃。
    private var settingsFooter: some View {
        HStack(spacing: 8) {
            backCapsule { ui.showSettings = false }

            Spacer(minLength: 0)

            footerButton("ellipsis") {
                ui.aboutFromSettings = true
                // 设置页收起来：两页都透明底色，叠在一起会透出下面的设置内容
                ui.showSettings = false
                ui.showAbout = true
            }
            footerButton("power") { onQuit() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // 同顶部条：底栏直接坐在系统液态玻璃上，不再另垫材质
    }

    /// 关于页：跟设置页同一套语言——顶部图标 + 名称，下面「信息」「反馈」两张玻璃卡片，
    /// 版权落在卡片和底栏之间。
    private var aboutPage: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 100, height: 100)

                Text("Sentry")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.top, 2)

                Text(L("有新版就提醒你，数据只存在本机。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)
            .padding(.bottom, 18)

            // 版本 / 检查更新这一行原来在设置页，现在搬到关于页——设置页里就不必再放一份
            aboutSection(L("信息")) {
                AboutValueRow(symbol: "laptopcomputer", title: L("系统"),
                              value: macOSName)
                AboutControlRow(symbol: "number", title: L("当前版本"),
                                showDivider: hasAvailableUpdate) {
                    HStack(spacing: 6) {
                        Text("\(updater.currentVersion)（\(appBuild)）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        updateActionView
                    }
                }
                // 有更新时把「发布说明」放这里：降级为次要入口，不再占主按钮误导成「点它更新」
                if case let .available(_, _, page, _) = updater.phase, let page = URL(string: page) {
                    AboutLinkRow(symbol: "doc.text", title: L("发布说明"),
                                 value: L("在浏览器打开"), showDivider: false) {
                        NSWorkspace.shared.open(page)
                    }
                }
            }

            aboutSection(L("反馈")) {
                AboutLinkRow(symbol: "link", title: "GitHub",
                             value: L("在浏览器打开")) {
                    NSWorkspace.shared.open(githubIssues)
                }
                AboutLinkRow(symbol: "envelope", title: L("邮件反馈"),
                             value: "2598492427@qq.com") {
                    NSWorkspace.shared.open(feedbackMail)
                }
                AboutLinkRow(symbol: "cup.and.saucer", title: L("请我喝杯咖啡"),
                             value: L("微信 / 支付宝"), showDivider: false) {
                    showDonateQR()
                }
            }

            Spacer(minLength: 0)

            Text(appCopyright)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 10)

            aboutFooter
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    /// 和设置页 section 同款：小号标题 + 系统玻璃卡片 + 行内细分隔线
    private func aboutSection<Content: View>(_ title: String,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .modifier(SettingsCard())
        }
        .padding(.bottom, 14)
    }

    /// 弹出微信 / 支付宝收款码：两张方卡并排，扫码后金额自填，不锁任何功能。
    /// 图片走 Bundle 资源（build.sh 会把 Resources/QR-*.png 打进 App）。
    private func showDonateQR() {
        let names = ["QR-WeChat", "QR-Alipay"]
        let images = names.compactMap {
            Bundle.main.url(forResource: $0, withExtension: "png").flatMap { NSImage(contentsOf: $0) }
        }
        guard images.count == 2 else { return }

        let alert = NSAlert()
        alert.messageText = L("请我喝杯咖啡")
        alert.informativeText = L("微信或支付宝扫码，金额随意。感谢你的支持！")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("好的"))

        let side: CGFloat = 150
        let gap: CGFloat = 10
        let panel = NSView(frame: NSRect(x: 0, y: 0,
                                         width: side * 2 + gap, height: side + 16))
        for (i, image) in images.enumerated() {
            let picture = NSImageView(frame: NSRect(x: CGFloat(i) * (side + gap), y: 16,
                                                    width: side, height: side))
            picture.image = image
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.wantsLayer = true
            picture.layer?.cornerRadius = 12
            picture.layer?.cornerCurve = .continuous
            picture.layer?.masksToBounds = true
            panel.addSubview(picture)
        }
        alert.accessoryView = panel
        alert.runModal()
    }

    private var aboutFooter: some View {
        // 横向边距交给 aboutPage 外层统一给，别自己再加一层——
        // 否则返回按钮会比设置页多缩进 14pt，两个底栏对不齐。
        HStack(spacing: 8) {
            // 从设置页翻过来的，返回就落回设置页；从列表翻过来的，返回就落回列表
            backCapsule {
                ui.showAbout = false
                if ui.aboutFromSettings { ui.showSettings = true }
            }
            Spacer(minLength: 0)
            footerButton("power") { onQuit() }
        }
        .padding(.vertical, 8)
    }

    private func backCapsule(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text(L("返回"))
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 8)
            // 系统玻璃按钮会在内容外补 4pt/边，所以内容给 18pt，画出来正好 26pt
            .frame(height: 18)
            .contentShape(Capsule())
        }
        .modifier(GlassCapsuleButton())
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var appCopyright: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? L("© 2026 Sentry · 保留所有权利")
    }

    /// 反馈邮件入口：收件人、标题、版本和系统版本都预填好，用户只补问题描述。
    /// 用 mailto 而不是只有 GitHub Issues，是因为不少用户打不开 GitHub。
    private var feedbackMail: URL {
        let version = "\(updater.currentVersion)（\(appBuild)）"
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = "2598492427@qq.com"
        mail.queryItems = [
            URLQueryItem(name: "subject", value: String(format: L("Sentry 反馈（版本 %@）"), updater.currentVersion)),
            URLQueryItem(name: "body",
                         value: String(format: L("\n\n\n——\n版本：%@\nmacOS：%@"), version, ProcessInfo.processInfo.operatingSystemVersionString))
        ]
        return mail.url!
    }

    /// 「关于」页里的系统行：只留主次版本号，完整 build 号太长会把一行撑满
    private var macOSName: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)"
    }

    private var githubIssues: URL {
        URL(string: "https://github.com/liaooabc/Sentry/issues")!
    }

    private var hasAvailableUpdate: Bool {
        if case .available = updater.phase { return true }
        return false
    }

    /// 关于页版本行右侧：按自更新状态给明确反馈，别让用户点了「检查更新」却什么都没发生。
    /// 有更新时主按钮直接是「更新并重启」，不用跳 GitHub 手动下 DMG；发布说明降级到下面。
    @ViewBuilder
    private var updateActionView: some View {
        switch updater.phase {
        case .checking:
            Text(L("检查中…"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .upToDate:
            // 已是最新时这一行空间很紧：绿勾 + 文字 + 按钮三者并排会把文字挤成两行。
            // 状态本身做成可点（点一下重新检查），去掉重复的按钮，文字稳定单行。
            Button { updater.check() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.green)
                    Text(L("已是最新版本"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help(L("检查更新"))
        case let .available(version, downloadURL, _, hasDMG):
            if hasDMG {
                ConfirmingButton(title: L("更新并重启"),
                                 dialogTitle: String(format: L("现在下载并安装 %@？"), version),
                                 confirmTitle: L("更新并重启"),
                                 message: L("会下载安装包、替换当前 App，然后自动重新打开。")) {
                    updater.install(version: version, downloadURL: downloadURL)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if let url = URL(string: downloadURL) {
                Button(L("下载")) { NSWorkspace.shared.open(url) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        case let .downloading(_, progress):
            Text(String(format: L("下载中 %d%%"), Int(progress * 100)))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .installing:
            Text(L("安装中…"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case let .failed(message):
            HStack(spacing: 6) {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button(L("重试")) { updater.check() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        case .idle:
            Button(L("检查更新")) { updater.check() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private var topBar: some View {
        // 扫描中不再显示进度条：试过三种做法（直接绑值、SwiftUI 补间、Core Animation），
        // 弹层里都换不来"匀速"，反而更卡。进度改成由底栏那颗扫描图标转圈表示。
        tabBar
        // 不垫任何自绘材质：上下栏就是 Apple 液态玻璃本身，
        // 滚动边缘的糊化交给系统 ScrollEdgeBlur。
    }

    // MARK: - 分段

    private static let barControlHeight: CGFloat = 26      // 分段轨道、按钮和搜索框的统一高度
    /// 顶栏右侧两颗按钮各占一半：(94 - 5) / 2。94 = 底栏三颗圆钮那一排的宽度（26×3 + 8×2）
    private static let halfControlWidth: CGFloat = (barControlHeight * 3 + 16 - 5) / 2
    /// 顶/底栏悬浮占位高度：顶栏 = padding 12 + 控件 26 + padding 8；底栏 = 8 + 26 + 8。
    /// 列表铺满面板后，用这两个值给 List 内容垫首末留白：静止时首行不压在栏下，
    /// 滚动时留白跟着内容一起走，行就能从毛玻璃栏背后穿过去。
    static let topInset: CGFloat = 46
    static let bottomInset: CGFloat = 42

    private var tabBar: some View {
        HStack(spacing: 8) {
            // 轨道是真的液态玻璃（系统 glassEffect），选中的那一段只是一层淡淡的中性胶囊：
            // 不用系统蓝，才对得上照片 App 那个 日/周/月/年。
            HStack(spacing: 2) {
                segButton(String(format: L("可更新 %d"), service.updateCount), index: 0)
                segButton(String(format: L("其他 %d"), rowGroups.reduce(0) { $0 + $1.rows.count }), index: 1)
            }
            .padding(3)
            .coordinateSpace(name: "tabTrack")
            .background(alignment: .topLeading) { tabPreview }
            .onPreferenceChange(TabFrameKey.self) { ui.tabFrames = $0 }
            .modifier(GlassTrack())

            Spacer(minLength: 0)

            // 一颗排序、一颗搜索，两颗平分这一块。
            // 整块宽度跟右下三颗圆钮那一排同宽（26×3 + 间距 8×2 = 94），高度 26、右边缘齐平 ——
            // 位置和宽度都跟换掉的那条常驻搜索框完全一致。
            //
            // 两种状态叠在一起做交叉淡入：两颗按钮淡出＋轻微内收，输入框淡入，
            // 都锚在右边缘，看上去就是同一块玻璃换了内容，而不是「跳一下」。
            // 收起只有一条判据 —— ui.searchActive：点面板里别处、Esc、⌘F 都只改它。
            // （以前还额外要求 !query.isEmpty，于是打过字之后输入框就再也收不回去，
            //   顶栏一直被它占着，排序图标看不见。）
            ZStack(alignment: .trailing) {
                HStack(spacing: 5) {
                    sortButton
                        .frame(width: Self.halfControlWidth, height: Self.barControlHeight)
                    searchButton
                        .frame(width: Self.halfControlWidth, height: Self.barControlHeight)
                }
                .opacity(ui.searchActive ? 0 : 1)
                .scaleEffect(ui.searchActive ? 0.9 : 1, anchor: .trailing)
                // 收起时（searchActive=false）按钮淡入得慢一点，撑住这 0.16 秒的空档；
                // 展开时先快点让开（0.09 秒），别和输入框叠在一起显脏
                .animation(ui.searchActive ? .easeOut(duration: 0.09) : .easeOut(duration: 0.16),
                           value: ui.searchActive)
                .allowsHitTesting(!ui.searchActive)

                if ui.searchActive {
                    searchFieldBar
                        // 错开一拍再淡入：两边同时半透明的话，三条横线会从「搜索」两个字里透出来，
                        // 中间那几帧又糊又乱。先让按钮退干净，输入框再浮出来。
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeIn(duration: 0.15).delay(0.04)),
                            removal: .opacity.animation(.easeOut(duration: 0.08))
                        ))
                }
            }
            .frame(width: Self.barControlHeight * 3 + 16, height: Self.barControlHeight)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        // 最近搜索：贴在搜索框正下方，只在「正在搜索、还没打字、有历史」时出现。
        // 用 padding 而不是 offset 往下推：offset 是渲染期的位移，不会写进布局，
        // 底下那个上报窗口坐标的探针就会拿到偏移前的位置（判断「点没点在浮层里」会错位）。
        .overlay(alignment: .topTrailing) {
            if ui.searchActive, ui.query.isEmpty, !ui.recentSearches.isEmpty {
                recentSearchesPanel
                    .padding(.trailing, 14)
                    .padding(.top, Self.barControlHeight + 18)
            }
        }
        // 动画只挂在 tabPreview 上（见那里）：之前挂在整条 HStack 上，
        // 切页签时连轨道那圈液态玻璃也跟着逐帧重绘，胶囊滑动就掉帧。
        // 换页签时键盘选中的行作废，免得按 ↓ 从上一个页签的位置开始数。
        // 注意要先判空再写：@Published 不管值变没变都会发通知，
        // 无脑赋值会让两页上百行跟着重新求值（切页签那 100ms 有一半是这里来的）
        .onChange(of: ui.tab) {
            if ui.keyRow != nil { ui.keyRow = nil }
        }
        // 两颗按钮是淡出藏起来的（不是移除），藏起来时收不到 onHover(false)，
        // 悬停色会留在开关上：等搜索框收起、按钮再淡回来时，就凭空亮着一颗。
        .onChange(of: ui.searchActive) {
            ui.sortHover.on = false
            ui.searchHover.on = false
        }
    }

    // MARK: - 顶栏右侧：排序 / 搜索

    /// 两颗按钮里的符号。尺寸和重心对齐分段控件的文字，别让图标看着比字大。
    /// active 用来标「有筛选词还生效」：搜索框收起之后，只剩这颗图标能提示列表被筛过。
    private func barGlyph(_ name: String, active: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    /// 顶栏两颗按钮共用的玻璃底。
    /// 排序那颗必须画在 Menu **外面**：Menu 会自己重绘 label，加在 label 上的
    /// glassEffect 会被吃掉 —— 实测只剩一个图标浮在那儿，跟旁边的搜索按钮不成对。
    @ViewBuilder private var barGlass: some View {
        if #available(macOS 26.0, *) {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            Capsule()
                .fill(Color.primary.opacity(0.06))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
    }

    /// 排序按钮：点开是系统菜单。用 SwiftUI 的 Menu 而不是自己弹 NSMenu ——
    /// 这里只是三条单选项，系统菜单的勾选态、明暗、键盘操作都是现成的，没必要自绘。
    private var sortButton: some View {
        ZStack {
            barGlass
            Menu {
                ForEach(SortMode.allCases, id: \.self) { mode in
                    Button {
                        service.setSort(mode)
                    } label: {
                        if service.settings.sort == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            } label: {
                barGlyph("line.3.horizontal.decrease")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
        .frame(width: Self.halfControlWidth, height: Self.barControlHeight)
        .contentShape(Capsule())
        .modifier(BarHoverTint(box: ui.sortHover))
        .onHover { ui.sortHover.on = $0 }
    }

    private var searchButton: some View {
        Button {
            // 输入框这时还不在视图树里，先把搜索态打开，等它建出来再要焦点
            ui.searchActive = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                NotificationCenter.default.post(name: .updateRadarFocusSearch, object: nil)
            }
        } label: {
            // 过滤词还在（收起了输入框、列表仍是筛过的）时，放大镜染成强调色
            barGlyph("magnifyingglass", active: !ui.query.isEmpty)
                .frame(width: Self.halfControlWidth, height: Self.barControlHeight)
                .modifier(GlassSearchField())
        }
        .buttonStyle(.plain)
        .modifier(BarHoverTint(box: ui.searchHover))
        .onHover { ui.searchHover.on = $0 }
    }

    /// 搜索态：整块 94 宽换回输入框，跟换成按钮之前完全一样（同位置、同宽度、同玻璃）
    private var searchFieldBar: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            SearchField(ui: ui)
                .frame(maxWidth: .infinity)
            // 清除按钮的位置常驻（没字的时候只是透明）：一出现一消失，
            // 整条胶囊的宽度就会跟着跳一下，段落轨道也会跟着挤。
            Button {
                ui.applySearch("")
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(ui.query.isEmpty ? 0 : 1)
            .disabled(ui.query.isEmpty)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(GlassSearchField())
        // 把这一整条胶囊的窗口坐标报出去：点在它上面（放大镜、文字、清除钮）不算「点别处」
        .background(WindowRectReporter { SearchHitAreas.shared.bar = $0 })
    }

    /// 搜索框下面的「最近搜索」浮层。宽度比搜索框宽一些，右边缘与搜索框对齐。
    private var recentSearchesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L("最近搜索"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L("清除")) { ui.clearRecentSearches() }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 11)
            .padding(.top, 9)
            .padding(.bottom, 5)

            ForEach(ui.recentSearches, id: \.self) { word in
                Button {
                    ui.applySearch(word)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(word)
                            .font(.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressablePlainButton())
            }
        }
        .frame(width: 210)
        .padding(.bottom, 7)
        .modifier(GlassCard())
        .background(WindowRectReporter { SearchHitAreas.shared.recent = $0 })
        .zIndex(2)
    }

    private func segButton(_ label: String, index: Int) -> some View {
        let selected = ui.tab == index
        return Button {
            // 切页签一定不能包在 withAnimation 里：整个列表会跟着换内容，
            // 一动画就成了「旧行淡出、新行滑动入场」，看起来就是列表在抖。
            // 动画只留给 tabBar 自己（见 tabBar 的 .animation）。
            // 两份列表一直挂着，这里只切可见性，不触发任何插入/删除，点下去立刻响应。
            ui.tab = index
        } label: {
            // 透明的那份半粗文本只是占位：选中要变粗，字一变粗字宽就变，
            // 玻璃轨道跟着一两个点地伸缩，切页签时看着就「晃」。锁住宽度最省事。
            ZStack {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .opacity(0)
                Text(label)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    // 文字颜色保持加动画之前的原样：选中主色、未选中次级色。
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.barControlHeight - 6)   // 轨道上下各留 3pt
            // 文字深浅跟着胶囊一起过渡（0.38s 和胶囊同拍），整条轨道不再做隐式动画
            .animation(.easeInOut(duration: 0.38), value: selected)
            .background {
                // 只量位置，不画背景：胶囊统一由 tabPreview 画，才能在两格之间滑动
                GeometryReader { proxy in
                    Color.clear.preference(key: TabFrameKey.self,
                                           value: [index: proxy.frame(in: .named("tabTrack"))])
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 选中胶囊：规整药丸，点击切换时在两格之间平滑左右滑动。
    /// 静止态和原来一模一样——13% 中性灰胶囊 + 主色文字；没有悬停预览、没有形变。
    private var tabPreview: some View {
        ZStack(alignment: .topLeading) {
            if let f = ui.tabFrames[ui.tab] {
                PillRect(rect: f)
                    .fill(Color.primary.opacity(0.13))
            }
        }
        .animation(.snappy(duration: 0.34), value: ui.tab)
        .allowsHitTesting(false)
    }

    // MARK: - 列表

    private var list: some View {
        // 两个页签各挂一份 List，且一直活着：换页签只切可见性，
        // 不会再让 NSTableView 插入/删除几十行（切到「其他」那半拍的迟钝就是这个），
        // 两份还各自记住自己的滚动位置。
        GeometryReader { _ in
            ZStack(alignment: .top) {
                // 每一页各自住在一个 NSHostingView 里（见 PageHost）：切页签只把宿主左右挪一下，
                // 页面内容既不会因为 ui.tab 变化而重新求值，也不会被裁掉不生成显示列表。
                // 之前两份 List 直接堆在 SwiftUI 里，切一次页签整页近百行全部重算，实测 100ms。
                PageHost(index: 0, ui: ui, service: service, visible: ui.tab == 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PageHost(index: 1, ui: ui, service: service, visible: ui.tab == 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if ui.tab == 0 ? visibleRows.isEmpty : rowGroups.isEmpty {
                    emptyState
                }
            }
        }
        .frame(maxHeight: .infinity)
        // 点更新通知：翻到「可更新」页，把那一行滚到中间并套上焦点框
        .onReceive(NotificationCenter.default.publisher(for: .urRevealRow)) { note in
            guard let id = note.object as? String else { return }
            ui.tab = 0
            // 等页签切换渲染完再滚
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                ui.keyRow = id
            }
        }
    }



    /// 空状态按 App Store「更新」页那张空图来：一句大字标题 + 一句灰色说明，不放图标。
    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Text(ui.tab == 0 ? L("无更新") : L("没有匹配的 App"))
                .font(.title.weight(.semibold))
                .foregroundStyle(.primary)
            Text(ui.tab == 0 ? L("所有 App 均为最新版本。") : L("换个关键词试试"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 底栏

    private var footer: some View {
        // 右键菜单已经取消，原来的「设置 / 检测更新 / 退出」全搬到底栏：
        // 左下「重新扫描」（带进度），右下三颗玻璃圆：关于、设置、退出。
        // 胶囊宽度取「可更新 / 其他」整条轨道（两格 + 轨道左右各 3pt padding），
        // 和顶栏共用同一个 14pt 左右边距，所以左边缘天然对齐。
        let trackWidth: CGFloat = {
            guard let a = ui.tabFrames[0], let b = ui.tabFrames[1] else { return 141 }
            return b.maxX - a.minX + 6
        }()
        return HStack(spacing: 8) {
            // 进度条只跟随「用户主动扫描」：后台静默检测不动它，避免没点却在走。
            ScanCapsule(checking: service.userScanning,
                        real: CGFloat(service.progress),
                        width: trackWidth,
                        hover: ui.scanHover) {
                service.requestUserScan()
            }

            Spacer()

            // 「关于 → 设置 → 退出」顺序，跟参考图同一套排列
            footerButton("ellipsis") {
                ui.aboutFromSettings = false
                ui.showAbout = true
            }
            footerButton("gearshape") { ui.showSettings = true }
            footerButton("power") { onQuit() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// 底栏按钮：用系统的玻璃按钮样式，悬停明暗由系统给；
    /// 内容框 18pt + 系统补充的 8pt = 画出来 26pt，和原来的尺寸一致
    private func footerButton(_ systemName: String,
                              spinning: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            footerGlyph(systemName, spinning: spinning)
        }
        .modifier(GlassCircleButton())
    }

    private func footerGlyph(_ systemName: String, spinning: Bool) -> some View {
        Group {
            if spinning {
                NativeSpinner()
                    .allowsHitTesting(false)
            } else {
                Image(systemName: systemName)
                    .font(.footnote.weight(.medium))
            }
        }
        .frame(width: 18, height: 18)
        .contentShape(Circle())
    }
}

/// 一页列表（「可更新」或「其他」）。它住在自己的 NSHostingView 里（见 PageHost），
/// 所以这里只关心「这一页怎么画」，不用管页签切换。
/// 行数据、搜索、展开这些由 @ObservedObject 的发布自动驱动。
private struct ListPage: View {
    let index: Int
    @ObservedObject var ui: UIState
    @ObservedObject var service: UpdateService

    private var rows: [AppRow] { computeVisibleRows(service, ui) }
    private var groups: [RowGroup] { computeRowGroups(service, ui) }

    // MARK: - 行右键菜单

    /// 右键落在哪一行：菜单跟着鼠标走，而鼠标一定停在被右键的那一行上，
    /// 所以直接用悬停状态反查，不用再做坐标换算
    private func hoveredRow() -> AppRow? {
        let visible = index == 0 ? rows : groups.flatMap(\.rows)
        return visible.first { ui.hovers.box(for: $0.id).on }
    }

    /// 行右键菜单：四项固定（打开 / 在访达中显示 / 忽略·提醒更新 / 卸载），
    /// 前面带 SF Symbol 图标。「可更新」页用「忽略更新」，其余页用「提醒更新」
    /// （点了就把忽略 / 已是最新的标记撤掉，之后有新版照常提醒）。
    private func rowMenu(_ row: AppRow, _ handler: MenuHandler) -> NSMenu {
        handler.reset()
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ run: @escaping () -> Void) {
            let item = handler.item(title, run)
            item.attributedTitle = menuTitle(title, symbol)
            menu.addItem(item)
        }
        add(L("打开"), "macwindow") { service.launch(row.app) }
        add(L("在访达中显示"), "folder") { service.reveal(row.app) }

        if index == 0 {
            add(L("忽略更新"), "eye.slash") { service.ignore(row.app) }
        } else {
            add(L("提醒更新"), "bell") {
                service.unignore(row.id)
                service.undismiss(row.id)
            }
        }

        if Uninstaller.canUninstall(row.app) {
            add(L("卸载"), "trash") {
                // 菜单收起后再弹确认框，避免在菜单跟踪循环里再开一个模态窗口
                DispatchQueue.main.async {
                    Uninstaller.present(for: row.app) { service.rescan() }
                }
            }
        }
        return menu
    }

    /// 系统菜单不画 NSMenuItem.image，只能把符号图塞进富文本附件里
    private func menuTitle(_ text: String, _ symbol: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: -2, width: 15, height: 13)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: "  " + text))
        } else {
            out.append(NSAttributedString(string: text))
        }
        return out
    }

    var body: some View {
        GeometryReader { _ in
            ScrollViewReader { proxy in
                // 共用高亮条压在 List 底下（行的背景是透明的），
                // 所以划过一行时看到的是同一块蓝底滑过去，而不是上一行灭、下一行亮
                ZStack(alignment: .topLeading) {
                HoverBarOverlay(page: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                List {
                // 顶部留白 = 顶栏高度：静止时首行落在栏下方，不被悬浮栏压住；
                // 一起滚动时这块留白滑走，后面的行就从顶栏毛玻璃背后穿过、被渐隐。
                Color.clear.frame(height: ContentView.topInset).id("top")
                    .listChrome()

                if index == 0 {
                    rowsSection(rows, tabIndex: 0)
                } else {
                    ForEach(Array(groups.enumerated()), id: \.element.key) { groupIndex, group in
                        if groupIndex > 0 {
                            Color.clear.frame(height: 8).listChrome()
                        }
                        // 「已是最新」不画分组标题：每行右侧已经写了「已是最新版本」，
                        // 再顶一行「已是最新 93」就是同一句话说两遍。其余分组标题照旧。
                        if group.key != "latest" {
                            groupHeader(group).listChrome()
                        }
                        // 没有标题就点不到折叠，这一组始终展开
                        if group.key == "latest" || !isCollapsed(group.key) {
                            rowsSection(group.rows,
                                        ignored: group.key == "ignored",
                                        tabIndex: 1)
                        }
                    }
                }
                // 底部留白 = 底栏高度：最后一行能滚到悬浮底栏上方，不被压住
                Color.clear.frame(height: ContentView.bottomInset)
                    .listChrome()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            // 行的右键菜单：自己用 AppKit 弹 NSMenu（见 RowMenuMonitor），
            // 这样系统不会给被右键的行再画一层直角高亮
            .background(RowMenuMonitor(active: { index == ui.tab },
                                       hoveredRow: { hoveredRow() },
                                       buildMenu: { rowMenu($0, $1) }))
            .defaultScrollAnchor(.top)
            .onChange(of: rows.count) {
                // 正在读某一行展开的说明时，别因为后台查完了就把列表甩回顶部
                if index == 0, ui.expanded.isEmpty { scrollTop(proxy) }
            }
            // 行的位置只有「展开说明时要滚一下」才用得上，由展开的那一行自己上报（见 RowView），
            // 收起的行不上报——之前每行都挂 GeometryReader + PreferenceKey，
            // 滚动时每帧都要把上百行的 CGRect 重新合并一遍，这就是上下滚卡顿的来源。
            // 键盘选中的行滚进视野中间；只由当前显示的这份列表来做
            .onChange(of: ui.keyRow) {
                guard index == ui.tab, let id = ui.keyRow else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            // 点开一行时**不滚动列表**。
            // 之前这里会在「说明长到面板外」时 scrollTo(.bottom)：点一下靠下的行，
            // 整列就往上顶一截（实测 PDF Squeezer 那行从 y46 顶到 y1、首行从 Mole
            // 变成 Logic Pro），看着就是「内容跳了一下」。现在展开只让这一行自己长高，
            // 列表位置完全不动；看不到底部的说明，用户自己滚一下即可。
            // （keyRow 也不再在点击时设置，见 rowsSection 的 onToggle——两个会自动
            //  滚动的入口都关掉，点简介才真正做到「原地展开」。）
            // 系统的滚动边缘效果：滑到顶/底时，被条遮住的那一段由系统做渐隐，
            // 不是我们自己画的渐变，所以深浅色、壁纸、透明度都跟系统一致。
            .modifier(ScrollEdgeBlur())
                }
            }
            .coordinateSpace(name: "urList")
        }
    }

    /// 归顶要**不带**动画：带 0.18s 动画的归顶会让整列行从旧位置滑到顶部，
    /// 用户看到的就是一次抖动。这里把动画显式关掉。
    private func scrollTop(_ proxy: ScrollViewProxy) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { proxy.scrollTo("top", anchor: .top) }
    }

    @ViewBuilder
    private func rowsSection(_ rows: [AppRow],
                             ignored: Bool = false,
                             tabIndex: Int) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            let anchorKey = "\(tabIndex)#\(row.id)"
            RowView(row: row,
                    service: service,
                    hover: ui.hovers.box(for: row.id),
                    anchorKey: anchorKey,
                    ignored: ignored,
                    expanded: ui.expanded.contains(row.id),
                    // 分隔线自己画：系统的会铺满整行，从图标左边就起，跟名字对不齐
                    showsDivider: index < rows.count - 1,
                    onToggle: {
                        // 点这一行只展开/收起更新说明，**不要动 keyRow**：
                        // keyRow 一变，下面的 .onChange 就会 scrollTo(.center)，
                        // 把整列往上顶一截 —— 用户看着就是「点简介时内容跳了一下」。
                        // keyRow 现在只留给键盘 ↑↓ 和通知深链（见 urRevealRow）。
                        // 也不包 withAnimation：点开/收起是即时的，跟切页签、
                        // 换行、展开全部一致；List 行高本来就一帧到位，包一层
                        // 反而会让文字颜色抢先跳变、和行高不同步。
                        ui.toggleExpanded(row.id)
                    },
                    // 键盘 ↑↓ 要按纵坐标排序，所有行都报位置（原来的做法是只报展开行，
                    // 为了省滚动时的测量开销 —— 但键盘导航依赖完整列表，只能都报）
                    onFrame: { ui.rowFramesByTab[tabIndex, default: [:]][row.id] = $0 })
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            // 选中色块的左边要压在「可更新」框的左边缘、右边压在搜索框的右边缘，
            // 也就是顶部条那 14pt 内边距。List 自己还会在左右各加 8pt / 9pt，
            // 这里补差：6 + 8 = 14，5 + 9 = 14。系统滑动时的裁剪边界也落在色块边上。
            .padding(.leading, 6)
            .padding(.trailing, 5)
            .id(row.id)
            // 滑动操作用系统的 swipeActions：跟手位移、越界回弹、松手动画都是 SwiftUI 自己做的。
            // allowsFullSwipe 关掉：滑到底不自动执行，必须点一下露出来的按钮才算数。
            // 触控板横划很容易滑过阈值，开着的时候「忽略 / 已是最新」会被误触，且不可逆。
            // 按钮里只放文字：用 Label 的话系统会把图标塞进胶囊、标题甩到胶囊外面，
            // 行又比系统默认行高得多，那个大胶囊 + 底下孤零零一行字就是最丑的地方。
            // 高度不再写死：行高 = 图标 40 + 上下内边距 4×2 = 48，
            // 滑出来的胶囊由系统按行高自己撑，改行内边距时不用同步这里
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if row.isUpdate {
                    Button { service.dismiss(row) } label: {
                        swipeLabel(L("已是最新"))
                    }
                    .tint(.green)
                } else if service.isDismissed(row.id) {
                    Button { service.undismiss(row.id) } label: {
                        swipeLabel(L("恢复提醒"))
                    }
                    .tint(.blue)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if ignored {
                    Button { service.unignore(row.id) } label: {
                        swipeLabel(L("恢复提醒"))
                    }
                    .tint(.blue)
                } else {
                    Button { service.ignore(row.app) } label: {
                        swipeLabel(L("忽略"))
                    }
                    .tint(.gray)
                }
            }
        }
    }

    /// 滑动操作的按钮标签：尺寸交给系统决定，不自己撑高度
    private func swipeLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
    }

    /// 搜索的时候强制展开，不然搜到的东西会藏在收起来的组里
    private func isCollapsed(_ key: String) -> Bool {
        ui.query.isEmpty && (ui.collapsedGroups[key] ?? false)
    }

    private func groupHeader(_ group: RowGroup) -> some View {
        let collapsed = isCollapsed(group.key)
        // 点击手势而不是 Button：组标题滚到跟前才建，Button 的控件/焦点链
        // 同样是滚动时的尖峰来源（跟行内 Button 一个道理）。
        return HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .imageScale(.small)
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
            Text(group.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(group.rows.count)")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 18)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            ui.collapsedGroups[group.key] = !(ui.collapsedGroups[group.key] ?? false)
        }
        .accessibilityElement()
        .accessibilityLabel(String(format: L("%@，%d 个"), group.title, group.rows.count))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            ui.collapsedGroups[group.key] = !(ui.collapsedGroups[group.key] ?? false)
        }
    }
}

/// 页签宿主：把一页列表放进独立的 NSHostingView，SwiftUI 这边只负责「这一页露出来还是藏起来」。
/// 藏的时候用 AppKit 的 alphaValue = 0，宿主始终待在原位、尺寸不变：
///   · SwiftUI 眼里这一页一直在显示，内容一直是渲染好的 —— 切回来只是把 alpha 从 0 拨回 1，
///     不用重新求值，摸过的滚轮位置也还在；
///   · 用 SwiftUI 的 opacity(0) 藏是不行的：SwiftUI 只把可见的那份生成显示列表，
///     藏起来的那页切回来是白的（踩过）；挪出边界也不行，首次显示要现算，第一次切换照样卡 100ms。
///   · 每次切页签让整页重新求值更不行：近百行全重算，实测 100ms，就是那个"慢半拍"。
private struct PageHost: NSViewRepresentable {
    let index: Int
    let ui: UIState
    let service: UpdateService
    let visible: Bool

    func makeNSView(context: Context) -> PageClipView {
        let page = NSHostingView(rootView: ListPage(index: index, ui: ui, service: service))
        page.autoresizingMask = [.width, .height]
        let clip = PageClipView()
        clip.addSubview(page)
        clip.page = page
        clip.setVisible(visible)
        return clip
    }

    func updateNSView(_ clip: PageClipView, context: Context) {
        clip.setVisible(visible)
    }
}

private final class PageClipView: NSView {
    weak var page: NSView?
    private var visible = true

    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        // 面板瞬时切换，无动画：任何淡入淡出都会要么叠字发花、要么中间空档一闪。
        // 动效全部交给上面的药丸滑块。
        page?.alphaValue = v ? 1 : 0
    }

    override func layout() {
        super.layout()
        page?.frame = bounds
    }

    /// 透明（alpha 0）的页在 AppKit 里仍然参与点击命中：它会盖在当前页上面把点击全吃掉。
    /// 所以隐藏的那一页必须在这里直接放行。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard visible else { return nil }
        return super.hitTest(point)
    }
}

/// List 的默认装饰（行内边距、白色底、分隔线）全部去掉，
/// 这样行外观完全由 RowView 自己决定，跟改造前的自绘列表一致。
private struct ListChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

extension View {
    func listChrome() -> some View { modifier(ListChrome()) }
}
