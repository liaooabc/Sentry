import AppKit
import SwiftUI

/// 单行、关于页的行组件、右键菜单。从 ContentView.swift 原样搬来（纯搬家，不改行为）。
/// 这里定义的类型若被 ContentView 用到，一律 internal（同模块可见），不再是 private。


// MARK: - 单行

/// 无边框按钮：按下时压暗一点点并轻微缩小，胶囊才有「按到了」的反馈
struct PressablePlainButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.10 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// 系统深浅色切换信号。
///
/// 可更新列表是 `List { ForEach }`，行视图会被复用缓存：系统外观切换时，别的面板里
/// 的 SwiftUI Image 会慢半拍重绘，但列表行里的 Image 因为缓存既不重建也不换
/// representation，表现就是「完全不变」。图标本身是未拍平的 NSImage（浅/深多套
/// representation 都在），所以这里监听到系统外观广播就 +1，给行里的 Image 套
/// `.id(version)` 强制重建——重建时 AppKit 会按新的 effectiveAppearance 选对那套。
final class AppearanceSignal: ObservableObject {
    static let shared = AppearanceSignal()
    @Published private(set) var version: Int = 0
    private var observer: NSObjectProtocol?

    private init() {
        // 系统深浅色切换是跨进程广播，必须监听 DistributedNotificationCenter；
        // 进程内的 NotificationCenter.default 收不到。
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            // 通知可能先于 AppKit 更新 effectiveAppearance 到达，晚一拍再触发重建，
            // 保证重建时拿到的是新外观对应的 representation（50ms，感知不到）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.version += 1
            }
        }
    }

    deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
    }
}

/// 展开说明里「展开全部 / 收起」的状态。
/// 这台机器只有 Command Line Tools，SwiftUI 的宏插件没有，`@State` 编不过，
/// 所以跟 HoverBox 一样走一个小 ObservableObject，按 App id 记。
final class NotesBox: ObservableObject {
    static let shared = NotesBox()

    /// 点过「展开全部」的行
    @Published private(set) var expanded: Set<String> = []

    func isExpanded(_ key: String) -> Bool { expanded.contains(key) }

    func toggle(_ key: String) {
        if expanded.contains(key) {
            expanded.remove(key)
        } else {
            expanded.insert(key)
        }
    }

    /// 行收起来时清干净：下次点开还是先看 8 行摘要
    func forget(_ key: String) {
        if expanded.contains(key) { expanded.remove(key) }
    }
}

/// 每行说明文字的自然高度：只用来判断要不要给「展开全部」。
/// 量到之后只通知**本行**重绘一次；不放进 NotesBox 单例（一发布会让所有行
/// 重排，近百行滚动时能卡半秒），也不用 @State（本机缺 SwiftUI 宏插件，编不过）。
final class RowMeasure: ObservableObject {
    @Published private(set) var natural: CGFloat = 0

    func set(_ h: CGFloat) {
        // 同值不发布：量高只会触发一次重绘，不会来回抖成无限循环
        if abs(natural - h) > 0.5 { natural = h }
    }

    /// List 会复用行视图：换了一个 App 就清掉上一个 App 的测量值
    func reset() {
        if natural != 0 { natural = 0 }
    }
}

struct RowView: View {
    let row: AppRow
    let service: UpdateService
    @ObservedObject var hover: HoverBox
    /// 系统深浅色切换时强制行内图标重建（List 行复用会缓存住 Image）
    @ObservedObject private var appearance = AppearanceSignal.shared
    /// 「展开全部」的状态（见 NotesBox 的说明）
    @ObservedObject private var notes = NotesBox.shared
    /// 本行说明文字的自然高度：量到后只重绘这一行，用来决定要不要给「展开全部」
    @StateObject private var measure = RowMeasure()
    /// 这一行的锚点名字：整页的高亮条靠它找到这一行的窗口坐标
    var anchorKey: String = ""
    var ignored: Bool = false
    /// 更新说明展开着没
    var expanded: Bool = false
    /// 行底要不要画分隔线（最后一行不画）
    var showsDivider: Bool = false
    var onToggle: () -> Void = {}
    /// 把自己在列表里的位置报给 UIState，键盘 ↑↓ 按它排序（见 moveKeyRow）
    var onFrame: (CGRect) -> Void = { _ in }

    var body: some View {
        rowContent
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                // 左半：图标 + 名字 + 版本 + 空白。点这片 = 展开/收起更新说明。
                // 这里用 onTapGesture 而不是 Button：Button 在 List 行里要建整套控件、
                // 焦点和悬停跟踪，近百行滚动时每新露出一行都要付一遍，实测单这一项
                // 就把滚动尖峰从 60ms 抬到 150ms。点击行为不变，无障碍用
                // accessibilityAction 补回来，VoiceOver 照样能「按」这一行。
                HStack(alignment: .center, spacing: 10) {
                    Image(nsImage: row.app.icon.light)
                        .id(appearance.version)   // 系统深浅色切换时强制重建，绕过 List 行复用缓存
                        .frame(width: PanelMetrics.iconSide, height: PanelMetrics.iconSide)

                    VStack(alignment: .leading, spacing: 1) {
                        // 字重跟系统菜单一致：正文普通体，不额外加粗
                        Text(row.app.name)
                            .font(.body)
                            .foregroundStyle(hover.on ? Color.white : Color.primary)
                            .lineLimit(1)
                        Text(row.subtitle)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(hover.on ? Color.white.opacity(0.8) : Color.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
                .onTapGesture { onToggle() }
                // 直接给 label，不走 children: .combine：combine 每次构建都要
                // 遍历合并子树，近百行滚动时每新露一行都付一遍
                .accessibilityElement()
                .accessibilityLabel("\(row.app.name)，\(row.subtitle)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onToggle() }

                // 右半：状态字 / 「更新」
                if ignored {
                    Text(L("已忽略"))
                        .font(.footnote)
                        .foregroundStyle(hover.on ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.tertiary))
                        .contentShape(Rectangle())
                        .onTapGesture { onToggle() }
                } else if row.isUpdate {
                    // 「更新」内部也已是点击手势（见 trailingContent），不再是 Button
                    trailing
                } else {
                    // 已是最新 / 检测失败 / 无检测源：这几个只是字，点一下也能展开说明
                    trailing
                        .contentShape(Rectangle())
                        .onTapGesture { onToggle() }
                }
            }
            // 头部这一行自己留上下 3pt 呼吸，不靠外层的 .frame(minHeight:46) 居中。
            // 原来收起时外层把 40pt 图标居中在 46pt 行里（图标离行顶 3pt），展开后
            // 内容超过 46pt 就不再居中，图标直接贴到行顶 —— 蓝框没动、图标上移 3pt，
            // 看着就是「展开简介后预选框离图标更近」。两种状态都显式留 3pt 就一致了。
            .padding(.vertical, PanelMetrics.rowVerticalPadding)

            // 更新说明：点开整块出现、收起整块消失，不做补间动画。
            // List（NSTableView）的行高本来就是一帧到位，硬加逐帧长高反而跟
            // 列表里其他即时交互（切页签、换行、展开全部）不统一。
            // 收起的行不建这一块：说明文字（几百字、可选中）是整行最贵的东西，
            // 近百行滚动时每露一行都排一遍字，正是「其他」页卡顿的来源。
            if expanded {
                notesBlock
                    // 可选中只在真正显示时挂：这是行里最贵的部件
                    .textSelection(.enabled)
            }
        }
        // 左右必须一样宽：之前右边多留 10pt 是为了躲滚动条，结果图标离左边 20pt、
        // 「更新」按钮离右边 23pt，看着就是歪的。外层的 8pt 已经够让滚动条错开了。
        .padding(.horizontal, 4)
        // 收起行给**固定**高度 46：List 背后是 NSTableView，行高固定时它能走
        // 「统一行高」的快速虚拟化路径，不用为每个新露出的行测量内容高度；
        // 之前用 minHeight，每行都要量一次，近百行滚动时就是那些 100ms+ 的尖峰。
        // 展开的那一行仍然让它自己撑高（一次只有一行展开，量一次无所谓）。
        .frame(height: expanded ? nil : PanelMetrics.rowHeight)
        // 报位置给键盘 ↑↓ 排序（点简介时的自动滚动已删，不再用它判断要不要滚）。
        // 高亮条用下面这个 AppKit 锚点定位，不依赖这里的 SwiftUI 坐标。
        .background {
            GeometryReader { g in
                Color.clear
                    .onChange(of: g.frame(in: .named("urList")), initial: true) { _, rect in
                        onFrame(rect)
                    }
            }
        }
        // 给高亮条定位的是这个 AppKit 锚点：它报的是窗口坐标，不经过 SwiftUI 的
        // 布局/滚动，行滚到哪它就在哪，不会被 List 的内边距带偏
        .background {
            RowAnchor(anchorKey: anchorKey, box: hover)
        }
        // 悬停的蓝底不画在行里，改成整页共用一块会滑动的（见 HoverBarView）：
        // 行里只留展开说明的淡底。
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.12))
                .opacity(expanded && !hover.on ? 1 : 0)
                .padding(.vertical, 1)
        }
        .contentShape(Rectangle())
        // 文字转白跟着高亮条同一条弹簧走，整行是一起「漫」过去的
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: hover.on)

        // 行收起来之后，「展开全部」也回到折叠态：下次点开这一行还是先看 8 行摘要，
        // 不会是上次留着的整段长文。顺带把量到的高度清掉，换个 App 复用这一行时重新量。
        .onChange(of: expanded) { _, now in
            if !now { notes.forget(row.app.id) }
        }
        // List 会复用行视图：换了一个 App 就必须清掉上一个 App 的测量值，
        // 否则一颗只有三行说明的行会继承上一行的一千字高度，白给一个「展开全部」
        .onChange(of: row.app.id) { _, _ in
            notes.forget(row.app.id)
            measure.reset()
        }

        // 分隔线：跟 App Store 的「最近更新」一致，从图标左边缘起、到内容右边缘止，
        // 也就是和整行的内容区同宽，不是对齐到文字。
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 0.5)
                    // 跟整行内容的左右内边距一致，两头一样齐
                    .padding(.horizontal, 4)
            }
        }
        .contentShape(Rectangle())
        // 右键菜单不在这里挂：SwiftUI 的 .contextMenu 挂在 List 行上时，系统会给那一行
        // 画一层通栏直角的高亮，和我们 12pt 圆角的行底叠在一起就多出一个方框。
        // 菜单改由 RowMenuMonitor 用 AppKit 弹（见文件下方的实现）。
    }

    // MARK: - 展开后的更新说明

    /// 更新说明常是「A • B • C」一长串，展开时按 • 断行，读起来才像一份说明
    private var noteLines: [String] {
        guard let notes = row.result?.notes else { return [] }
        let bullet = notes.replacingOccurrences(of: "•", with: "\n• ")
        let lines = bullet
            .replacingOccurrences(of: "\r", with: "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "•" }
        return lines.isEmpty ? [notes] : lines
    }

    /// 折叠时露出多少说明：8 行。footnote 在 macOS 上一行约 16pt（字 12 + 行距），
    /// 断行是按 • 分的段，段内还会自己折行，所以这里量的是「像素高度」不是「条数」。
    private var notesPreviewHeight: CGFloat { 8 * 16 }

    private var notesExpanded: Bool { notes.isExpanded(row.app.id) }

    /// 自然高度超过预览高度才算「长说明」，要给它「展开全部」。
    /// 高度记在本行自己的 RowMeasure 上：量到后只重绘这一行，
    /// 不放全局字典、不发布给所有行，近百行滚动时才不会卡那 0.5s。
    private var notesIsLong: Bool { measure.natural > notesPreviewHeight + 2 }

    /// 说明本体：抽出来是为了能在它身上挂「先量高、再裁剪」的修饰符
    @ViewBuilder
    private var noteText: some View {
        if noteLines.isEmpty {
            Text(L("这个 App 的更新源没带更新说明"))
                .font(.footnote)
                .foregroundStyle(hover.on ? AnyShapeStyle(Color.white.opacity(0.7)) : AnyShapeStyle(.tertiary))
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(noteLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(hover.on ? Color.white.opacity(0.85) : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var notesBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            noteText
                // 先量自然高度（量在裁剪之前）：只有没被压扁的时候才知道它到底多长。
                // 量到后只通知本行重绘一次，「展开全部」按钮据此决定要不要出现
                .background {
                    GeometryReader { g in
                        Color.clear
                            .onChange(of: g.size.height, initial: true) { _, h in
                                measure.set(h)
                            }
                    }
                }
                // 折叠态压到 8 行高。Permute 那种源给的是一千多字一整段、
                // 既没有 • 也没有换行，不压一下展开就把整个列表顶出屏幕。
                .frame(maxHeight: notesExpanded ? nil : notesPreviewHeight, alignment: .top)
                .clipped()
                // 折叠时底部淡出，别让最后一行被一刀切成半截字
                .mask(alignment: .top) {
                    if notesIsLong && !notesExpanded {
                        LinearGradient(
                            stops: [.init(color: .black, location: 0),
                                    .init(color: .black, location: 1 - 20 / notesPreviewHeight),
                                    .init(color: .clear, location: 1)],
                            startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle().fill(Color.black)
                    }
                }

            if notesIsLong {
                textButton(notesExpanded ? L("收起") : L("展开全部")) {
                    notes.toggle(row.app.id)
                }
            }

            // 去处放最下面：先读这次更新了什么，再决定要不要点进去。
            // 「在 Finder 中显示」去掉了：右键菜单里本来就有，不用占一行位置。
            // 两个链接都没有的（检测失败这类）整行不画，否则会留一条空的间距。
            // 往右缩进 8pt：这一行在行底，左边正是高亮条 12pt 圆角的位置，
            // 贴着左边缘的话「打」字会被圆弧切掉一角。
            if row.result?.downloadURL != nil || row.result?.homepage != nil {
                HStack(spacing: 12) {
                    if row.result?.downloadURL != nil {
                        textButton(L("打开下载页")) { service.openUpdate(for: row) }
                    }
                    if row.result?.homepage != nil {
                        textButton(L("官网")) { service.openSite(for: row) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8)
            }
        }
        .padding(.top, 2)
        // 底部留白：高亮条是照着整行画的，内容贴到边上线上的圆角就会切到字。
        // 5pt 刚好让最后一行字（链接行）离高亮条底边的圆弧有一段距离。
        .padding(.bottom, 5)
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote)
                // 悬停时整行是强调蓝，链接再用强调色就看不见了，转白字
                .foregroundStyle(hover.on ? Color.white : Color.accentColor)
        }
        .buttonStyle(.plain)
    }

    /// 状态字只有这一处定义：行尾的「已是最新版本」「检测失败」都走它
    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            // 跟名字旁边那行版本号一样用系统的次要色：深色下是白、浅色下是黑，
            // 不再写死半透明白（浅色面板上那行字几乎看不见）
            .foregroundStyle(hover.on ? Color.white : Color.secondary)
    }

    /// 右侧这一列统一 82pt 宽、居中：「更新」「已是最新版本」「检测失败」的中线
    /// 都压在搜索框的中线上，不会各行右对齐得参差不齐。
    private var trailing: some View {
        trailingContent
            .frame(width: 82, alignment: .center)
    }

    @ViewBuilder
    private var trailingContent: some View {
        switch row.status {
        case .updateAvailable:
            // 照系统菜单的做法：右侧那一列（快捷键 / 取值）在未高亮时是「次要色」，
            // 高亮后才提到纯白。次要色跟着明暗模式走，浅色面板下是黑、深色下是白。
            // 用点击手势而不是 Button：Button 在 List 行里要建整套控件、焦点链、
            // 悬停跟踪，近百行滚动时每新露出一行都要付一遍，这是滚动尖峰的大头。
            // 这是个真操作（打开下载页），无障碍用 isButton + action 补回来。
            Text(L("更新"))
                .font(.subheadline)
                .foregroundStyle(hover.on ? Color.white : Color.secondary)
                .padding(.vertical, 4.5)
                .contentShape(Rectangle())
                .onTapGesture { service.openUpdate(for: row) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { service.openUpdate(for: row) }
        case .upToDate:
            // 行尾照旧写「已是最新版本」；页签里的分组标题不再重复这句话
            statusText(L("已是最新版本"))
        case .failed:
            // 图标在前、字在后。图标沿用之前那一版：9pt 三角、不额外偏移。
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .imageScale(.small)
                    .foregroundStyle(warnAmber)
                statusText(L("检测失败"))
            }
            // 为什么失败：副标题只放得下一句短的，完整原文（限流、超时…）放悬停提示
        case .unknown:
            Text(L("无检测源"))
                .font(.caption2)
                .foregroundStyle(hover.on ? Color.white : Color.secondary)
        }
    }
}

/// 「关于」页的图标：跟设置行同一个尺寸和底色
private struct AboutIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.75))
            .frame(width: 20, height: 20)
            .background(Circle().fill(Color.primary.opacity(0.05)))
    }
}

/// 「关于」页的信息行：图标 + 标题 + 右侧只读值
struct AboutValueRow: View {
    let symbol: String
    let title: String
    let value: String
    var showDivider = true

    var body: some View {
        HStack(spacing: 9) {
            AboutIcon(symbol: symbol)
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if showDivider { RowDivider() }
        }
    }
}

/// 「关于」页的操作行：图标 + 标题 + 右侧控件（检查更新 / 安装按钮）
struct AboutControlRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var showDivider = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 9) {
            AboutIcon(symbol: symbol)
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if showDivider { RowDivider() }
        }
    }
}

/// 「关于」页的反馈行：整行可点，右侧值 + 小箭头
struct AboutLinkRow: View {
    let symbol: String
    let title: String
    var value: String? = nil
    var showDivider = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                AboutIcon(symbol: symbol)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 6)
                if let value {
                    Text(value)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) {
                if showDivider { RowDivider() }
            }
        }
        .buttonStyle(.plain)
    }
}

private struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 29)
    }
}

// MARK: - 行右键菜单（AppKit）

/// 右键菜单的每个条目存一个闭包。NSMenuItem 的 target 是弱引用，
/// 得有个对象在菜单弹出期间活着，闭包才不会丢。
final class MenuHandler: NSObject {
    private var actions: [() -> Void] = []

    func reset() { actions.removeAll() }

    func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        actions.append(action)
        let item = NSMenuItem(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        item.target = self
        item.tag = actions.count - 1
        return item
    }

    @objc private func fire(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}

/// 自己接右键、自己弹 NSMenu。
/// 不用 SwiftUI 的 .contextMenu，是因为它挂在 List 行上时，系统会给那一行再画一层
/// 通栏直角的高亮块，和行底的 12pt 圆角叠在一起就多出一个方框。
struct RowMenuMonitor: NSViewRepresentable {
    let active: () -> Bool
    let hoveredRow: () -> AppRow?
    let buildMenu: (AppRow, MenuHandler) -> NSMenu

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(view: view, active: active,
                                    hoveredRow: hoveredRow, buildMenu: buildMenu)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(view: nsView, active: active,
                                   hoveredRow: hoveredRow, buildMenu: buildMenu)
    }

    final class Coordinator {
        private weak var host: NSView?
        private var active: () -> Bool = { false }
        private var hoveredRow: () -> AppRow? = { nil }
        private var buildMenu: (AppRow, MenuHandler) -> NSMenu = { _, _ in NSMenu() }
        private let handler = MenuHandler()
        private var monitor: Any?

        func install(view: NSView, active: @escaping () -> Bool,
                     hoveredRow: @escaping () -> AppRow?,
                     buildMenu: @escaping (AppRow, MenuHandler) -> NSMenu) {
            update(view: view, active: active, hoveredRow: hoveredRow, buildMenu: buildMenu)
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self,
                      self.active(),
                      event.window?.isVisible == true,
                      let host = self.host,
                      let row = self.hoveredRow()
                else { return event }
                let menu = self.buildMenu(row, self.handler)
                menu.popUp(positioning: nil,
                           at: host.convert(event.locationInWindow, from: nil),
                           in: host)
                return nil
            }
        }

        func update(view: NSView, active: @escaping () -> Bool,
                    hoveredRow: @escaping () -> AppRow?,
                    buildMenu: @escaping (AppRow, MenuHandler) -> NSMenu) {
            host = view
            self.active = active
            self.hoveredRow = hoveredRow
            self.buildMenu = buildMenu
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

