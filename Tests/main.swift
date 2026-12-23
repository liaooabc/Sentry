import AppKit
import Foundation

// 轻量断言：失败退出码非零，方便接进 build.sh 或 CI。
var failures = 0

func expect(_ cond: Bool, _ name: String) {
    if cond { print("PASS  \(name)") } else { print("FAIL  \(name)"); failures += 1 }
}

func expectEqual<T: Equatable>(_ actual: T?, _ expected: T, _ name: String) {
    let ok = actual.map { $0 == expected } ?? false
    if ok {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name)（期望 \(expected)，实际 \(actual.map { "\($0)" } ?? "nil")）")
        failures += 1
    }
}

// MARK: - cleanVersion：cask 版本号清洗
// 回归点：4.0.0-beta.1 不能被截成 4.0.0（否则 beta 被当成正式更新推出去）。

expectEqual(Cask.cleanVersion("1.2.3,456"), "1.2.3", "cleanVersion 逗号后缀截断")
expectEqual(Cask.cleanVersion("3.6.7-dbc92f97"), "3.6.7", "cleanVersion commit 后缀截断")
expectEqual(Cask.cleanVersion("4.0.0-beta.1"), "4.0.0-beta.1", "cleanVersion 保留 beta 后缀")
expectEqual(Cask.cleanVersion("2026.3.1"), "2026.3.1", "cleanVersion 普通版本原样")
expectEqual(Cask.cleanVersion(" 2.1.0 "), "2.1.0", "cleanVersion 去首尾空格")
expect(Cask.cleanVersion("v1.2") == nil, "cleanVersion 非数字开头拒绝")

// MARK: - isPrereleaseVersion

expect(isPrereleaseVersion("4.0.0-beta.1"), "beta.1 判为测试版")
expect(isPrereleaseVersion("1.2.3rc1"), "rc1 连写判为测试版")
expect(!isPrereleaseVersion("4.0.0"), "正式版不误判")
expect(!isPrereleaseVersion("2026.3.1"), "日期版本不误判")

// MARK: - isBuildOnlyBump：cask 把构建号拼进版本号时的假更新
// 回归点：元宝本机 2.95.1 / build 611，cask 记 2.95.1.611；
// 剪映本机 11.9.2，cask 记 11.9.2.13615。都是最新版，却挂「可更新」。
// 旧规则尾段 >=6 位只认 Office 的日期构建号，漏掉了这两种短构建号。

expect(Cask.isBuildOnlyBump("2.95.1.611", over: "2.95.1", build: "611"),
       "元宝：尾段 == 本机 build（611）→ 同一版本")
expect(Cask.isBuildOnlyBump("11.9.2.13615", over: "11.9.2", build: "11.9.2"),
       "剪映：尾段 13615（5 位）→ 构建号，同一版本")
expect(Cask.isBuildOnlyBump("16.114.26101123", over: "16.114", build: "16.114.26102031"),
       "Office：尾段 26101123（8 位）→ 构建号，同一版本")
expect(Cask.isBuildOnlyBump("1.2.3.4567", over: "1.2.3", build: nil),
       "没给 build 时，尾段 >=4 位仍判构建号")
expect(!Cask.isBuildOnlyBump("1.14.5", over: "1.14.4", build: nil),
       "正常补丁版尾段 1 位 → 真是更新，不能压掉")
expect(!Cask.isBuildOnlyBump("1.14.4.5", over: "1.14.4", build: "5x"),
       "尾段 1 位且对不上 build → 真是更新")
expect(!Cask.isBuildOnlyBump("2.0.0-beta.1", over: "2.0.0", build: nil),
       "尾段带字母（beta）→ 不是构建号")
expect(!Cask.isBuildOnlyBump("1.2.3", over: "1.2.3", build: nil),
       "版本相同（段数没变）→ 不进构建号分支")
expect(!Cask.isBuildOnlyBump("2.0.0.1234", over: "1.0", build: nil),
       "前缀不一致 → 不是同一版本的构建号")

// MARK: - Scanner.hasAppStoreReceipt：假收据识别
// 回归点：第三方直装版塞的 20 字节「收据」只有一行安装站网址，
// 不能当成商店包（否则被钉死在 iTunes 查询上，无检测源）。

private func makeApp(withReceipt data: Data?) -> String {
    let root = NSTemporaryDirectory()
        + "ur-receipt-\(UUID().uuidString)/Fake.app/Contents/_MASReceipt"
    try! FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    if let data {
        try! data.write(to: URL(fileURLWithPath: root + "/receipt"))
    }
    let contents = (root as NSString).deletingLastPathComponent
    return (contents as NSString).deletingLastPathComponent
}

let noReceipt = makeApp(withReceipt: nil)
expect(!Scanner.hasAppStoreReceipt(at: noReceipt), "没有收据：不算商店包")

let emptyReceipt = makeApp(withReceipt: Data())
expect(Scanner.hasAppStoreReceipt(at: emptyReceipt), "0 字节收据：仍按商店包算")

let fakeReceipt = makeApp(withReceipt: "https://macked.app/".data(using: .utf8))
expect(!Scanner.hasAppStoreReceipt(at: fakeReceipt), "20 字节网址收据：伪造，不算商店包")

let bigReceipt = makeApp(withReceipt: Data(count: 2048))
expect(Scanner.hasAppStoreReceipt(at: bigReceipt), "2KB 收据：算商店包")

let smallAppleReceipt = makeApp(withReceipt: Data(repeating: 0x20, count: 300)
    + "Apple Inc.".data(using: .utf8)!)
expect(Scanner.hasAppStoreReceipt(at: smallAppleReceipt), "小但带 Apple 签发串：算商店包")

// MARK: - Cask.bundleIds：从 uninstall 段提取 bundle id
// 回归点：.plist / .app 结尾的字符串不能混进来（trae-cn 的映射就是这么缺的）。

let traeObj: [String: Any] = [
    "artifacts": [
        ["uninstall": ["quit": ["cn.trae.app", "cn.trae.ShipIt"],
                       "delete": ["/Applications/Trae CN.app", "~/Library/Preferences/cn.trae.app.plist"]]]
    ]
]
let traeIds = Cask.bundleIds(in: traeObj)
expect(traeIds.contains("cn.trae.app"), "bundleIds 提取裸 id")
expect(traeIds.contains("cn.trae.shipit") || traeIds.contains("cn.trae.ShipIt"), "bundleIds 提取 ShipIt")
expect(!traeIds.contains("cn.trae.app.plist"), "bundleIds 过滤 .plist")
expect(!traeIds.contains("/applications/trae"), "bundleIds 不收路径")

let zapOnly: [String: Any] = ["artifacts": [["zap": ["trash": ["~/Library/x.y.z"]]]]]
expect(Cask.bundleIds(in: zapOnly).isEmpty, "zap/trash 段不参与提取")

// MARK: - PanelMetrics：10 行必须正好填满列表区

expect(PanelMetrics.topBarHeight + PanelMetrics.visibleRows * PanelMetrics.rowHeight
       + PanelMetrics.footerHeight == PanelMetrics.height,
       "10 行行高 + 顶部条 + 底栏 = 面板高（否则最后一行会被底栏压住或露出半行）")
expect(PanelMetrics.rowHeight == 46, "行高按当前面板尺寸应为 46")
expect(PanelMetrics.rowVerticalPadding * 2 + PanelMetrics.iconSide == PanelMetrics.rowHeight,
       "图标 + 上下留白 = 行高")

// MARK: - ScrollGestureAxis：横滑与纵向滚动的区分
// 回归点：把竖滚误判成横滑，蓝块会跟着行跳；把横滑误判成竖滚，蓝块冻在原地。

expect(ScrollGestureAxis.isHorizontal(deltaX: 40, deltaY: 0), "纯横向 → 算横滑")
expect(ScrollGestureAxis.isHorizontal(deltaX: -40, deltaY: 0), "左滑（负 dx）→ 算横滑")
expect(!ScrollGestureAxis.isHorizontal(deltaX: 0, deltaY: 40), "纯纵向 → 不算横滑")
expect(!ScrollGestureAxis.isHorizontal(deltaX: 3, deltaY: 40), "纵向为主、带横向抖动 → 不算横滑")
expect(ScrollGestureAxis.isHorizontal(deltaX: 40, deltaY: 3), "横滑为主、带竖向抖动 → 算横滑")
expect(!ScrollGestureAxis.isHorizontal(deltaX: 20, deltaY: 20), "两轴相等 → 保守算纵向")
expect(!ScrollGestureAxis.isHorizontal(deltaX: 0.3, deltaY: 0), "极小位移 → 不算横滑")

// MARK: - Scanner.displayName：面板里的名字 = Finder 里显示的名字
// 回归点 1：曾用 CFBundleDisplayName，出现 "Affinity for China"、"wpsoffice"、"Canva可画"。
// 回归点 2：改成直接取 .app 文件名后，Apple 的 "Compressor Creator Studio.app"
//           在面板里显示成 "Compressor Creator Studio"，而 Finder 里叫 "Compressor"。

expectEqual(Scanner.fileNameStem(of: "/Applications/Affinity.app"), "Affinity",
            "兜底：普通 app → 去掉 .app")
expectEqual(Scanner.fileNameStem(of: "/Applications/Comfy .app"), "Comfy",
            "兜底：文件名尾部带空格 → 裁掉空格")
expectEqual(Scanner.fileNameStem(of: "/Applications/Adobe Photoshop 2027/Adobe Photoshop 2027.app"),
            "Adobe Photoshop 2027", "兜底：厂商目录下的 app → 取自身文件名")
expectEqual(Scanner.fileNameStem(of: "/Applications/Douyin Webcast Mate.app/"), "Douyin Webcast Mate",
            "兜底：路径尾部带斜杠 → 仍能取到名字")

// 真实包校验：包名带 "Creator Studio" 的 Apple App，要显示成 Finder 里的短名
let compressor = "/Applications/Compressor Creator Studio.app"
if FileManager.default.fileExists(atPath: compressor) {
    expectEqual(Scanner.displayName(forPath: compressor), "Compressor",
                "Creator Studio 包 → 显示 Finder 名 Compressor（不是包名）")
}
let affinity = "/Applications/Affinity.app"
if FileManager.default.fileExists(atPath: affinity) {
    expectEqual(Scanner.displayName(forPath: affinity), "Affinity",
                "Affinity → 显示 Affinity（不是 CFBundleDisplayName 的 for China）")
}
// 回归点 3：豆包的中文名只在 zh_CN.lproj 里。
// 断言必须跟着系统语言走：中文系统 Finder 显示「豆包」，
// 英文系统（本机 en-001）显示 "Doubao" —— 两种都是 displayName 的正确结果，
// 硬编码任何一种都会在另一种语言的环境上假失败（这正是接进 build.sh 后暴露的第一个问题）。
let doubao = "/Applications/Doubao.app"
if FileManager.default.fileExists(atPath: doubao) {
    let zhPref = (UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? [""])
        .contains { $0.hasPrefix("zh") }
    expectEqual(Scanner.displayName(forPath: doubao),
                zhPref ? "豆包" : "Doubao",
                zhPref ? "Doubao.app → 显示中文名 豆包" : "英文系统 Doubao.app → 显示 Doubao（正确，不是代码回归）")
}

// MARK: - Cask 映射表：换过产品线的 App 不许钉在老 cask 上
// 回归点：com.topazlabs.TopazGigapixel 曾被映射到已废弃的 topaz-gigapixel-ai（8.4.4），
// 结果装了 1.5.0 的用户永远看到「可更新 → 8.4.4」。

expectEqual(Cask.vendorPrefix("com.topazlabs.Topaz-Video"), "com.topazlabs",
            "厂商前缀：取前两段")
expectEqual(Cask.vendorPrefix("com.google.GeminiMacOS"), "com.google", "厂商前缀：Google")
expect(Cask.vendorPrefix("com.tdesktop.Telegram") != Cask.vendorPrefix("ru.keepcoder.Telegram"),
       "厂商前缀不同 → 同名不同 App 仍会被挡下")

let mapPath = "Resources/cask-map.json"
if let data = FileManager.default.contents(atPath: mapPath),
   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
   let bundles = obj["bundles"] as? [String: String] {
    expectEqual(bundles["com.topazlabs.TopazGigapixel"], "topaz-gigapixel",
                "Topaz Gigapixel → 新版 cask（不是废弃的 -ai）")
    expectEqual(bundles["com.topazlabs.TopazPhoto"], "topaz-photo",
                "Topaz Photo → 新版 cask（不是废弃的 -ai）")
    expectEqual(bundles["com.google.GeminiMacOS"], "google-gemini", "Gemini → google-gemini")
    expectEqual(bundles["com.netease.uuremote"], "uuremote", "UU远程 → uuremote")
    // Hermes Agent：本体 bundle id 是 com.nousresearch.hermes-bundled（不是老的 com.nousresearch.hermes），
    // 必须映射到 hermes-desktop 才能走 cask 检测，否则一直「无检测源」。
    expectEqual(bundles["com.nousresearch.hermes-bundled"], "hermes-desktop",
                "Hermes 本体 → hermes-desktop（走 cask 检测）")
    // 回归点：Telegram 有两套，两个 cask 的 .app 都叫 Telegram.app。
    // 自动取舍按 token 字母序把 Telegram Desktop（7.x）钉到了原生版（13.x）上，
    // 结果本机装了 7.4.4 却一直显示「无检测源」。
    expectEqual(bundles["com.tdesktop.Telegram"], "telegram-desktop",
                "Telegram Desktop → telegram-desktop（不是原生版 telegram）")
    expectEqual(bundles["ru.keepcoder.Telegram"], "telegram", "原生版 Telegram 仍归 telegram")
    // Hermes 官网/下载页分开：cask 的 homepage 是 /desktop（下载页），
    // 官网主站要用 hermesagent.com，两个按钮必须指对地方。
    if let links = obj["links"] as? [String: [String: String]],
       let hermes = links["com.nousresearch.hermes-bundled"] {
        expectEqual(hermes["homepage"], "https://hermesagent.com", "Hermes 官网 → 新主站")
        expectEqual(hermes["download"], "https://hermesagent.com/desktop", "Hermes 下载页 → /desktop")
    } else {
        print("FAIL  cask-map.json 缺 links.hermes-bundled（官网/下载页会都跳到下载页）")
    }
    // vendor/electron 通道的更新页/release 页：官网要推到主站，下载页保留原地址，
    // 否则「官网」按钮会打开 releases 页而不是厂商主页。
    let splitLinks: [String: (String, String)] = [
        "com.nssurge.surge-mac": ("https://nssurge.com", "https://dl.nssurge.com/mac/v6/Surge-latest.zip"),
        "com.bohemiancoding.sketch3": ("https://www.sketch.com", "https://www.sketch.com/updates/"),
        "md.obsidian": ("https://obsidian.md", "https://obsidian.md/download"),
        "com.stablyai.orca": ("https://github.com/stablyai/orca", "https://github.com/stablyai/orca/releases"),
        "app.openbot.desktop": ("https://github.com/openbot-hub/openbot", "https://github.com/openbot-hub/openbot/releases"),
        "com.github.zyfun": ("https://github.com/Hiram-Wong/zyfun", "https://github.com/Hiram-Wong/zyfun/releases"),
        "cn.toside.music.desktop": ("https://github.com/lyswhut/lx-music-desktop", "https://github.com/lyswhut/lx-music-desktop/releases"),
        "UVR": ("https://github.com/Anjok07/ultimatevocalremovergui", "https://github.com/Anjok07/ultimatevocalremovergui/releases"),
    ]
    if let linksAll = obj["links"] as? [String: [String: String]] {
        for (bid, want) in splitLinks {
            let got = linksAll[bid]
            expectEqual(got?["homepage"], want.0, "\(bid) 官网 → 主站")
            expectEqual(got?["download"], want.1, "\(bid) 下载页 → 保留原地址")
        }
        expectEqual(linksAll["com.hezongyidev.Bob"]?["homepage"], "https://bobtranslate.com/",
                    "Bob 官网 → 翻译软件主站（不是 bobwallet.io）")
        expectEqual(linksAll["com.hezongyidev.Bob"]?["download"], "https://apps.apple.com/cn/app/id1630034110",
                    "Bob 下载页 → Mac App Store 页")
    }
    // Bob（翻译 OCR）不能撞 kyokan-bob（Bob Wallet）：文件名映射删掉、bundle 明文排除、商店兜底
    if let apps = obj["apps"] as? [String: String] {
        expect(apps["bob.app"] == nil, "bob.app 不再错映射到 kyokan-bob（Bob Wallet）")
    }
    if let known = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Resources/known-apps.json"))) as? [String: Any],
       let store = known["appStore"] as? [String: String] {
        expectEqual(store["com.hezongyidev.Bob"], "fallback", "Bob 走 App Store 兜底取真实版本")
    }
    // 国行 Affinity：名字跟国际版 cask affinity 撞了，但版本各自走，明文排除。
    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let excluded = obj["exclude"] as? [String] {
        expect(excluded.contains("com.canva.affinity-cn"), "国行 Affinity 排除国际版 cask")
        expect(excluded.contains("com.nousresearch.hermes"), "Hermes 本体排除 cask（版本写死 0.0.0，靠自更新）")
        expect(excluded.contains("com.nousresearch.hermes.setup"), "Hermes 安装器壳也排除 cask")
        expect(excluded.contains("com.hezongyidev.Bob"), "Bob 明文排除 cask（避免撞 Bob Wallet）")
    } else {
        print("FAIL  cask-map.json 缺 exclude 段（国行 Affinity / Hermes 会误报）")
    }
} else {
    print("SKIP  找不到 \(mapPath)（不在仓库根目录跑？）")
}

// MARK: - normalizeURL：修 electron split("/") 吞空段造成的单斜杠坏链接
// 回归点：Canva / Comfy / TapNow 等一批 electron App 的官网/下载页存成 https:/xxx.dmg，
// curl 能容错但 NSWorkspace 打不开，用户点了没反应。
expectEqual(normalizeURL("https:/desktop-release.canva.cn/Canva.dmg"),
            "https://desktop-release.canva.cn/Canva.dmg", "少斜杠：https:/ → https://")
expectEqual(normalizeURL("http:/download.foo.com/a.zip"),
            "http://download.foo.com/a.zip", "http 单斜杠也修")
// opencode：yml 的 url 是完整地址，被当文件名拼到目录后 → 取第二段真实地址
expectEqual(normalizeURL("https://opencode.ai/update/api/https://opencode.ai/files/bin/2.5.1/app.dmg"),
            "https://opencode.ai/files/bin/2.5.1/app.dmg", "完整 URL 重复拼接 → 取真实地址")
expectEqual(normalizeURL("https://normal.example.com/a.dmg"),
            "https://normal.example.com/a.dmg", "正常 URL 原样不动")
expect(normalizeURL(nil) == nil, "nil 输入 → nil")

// MARK: - electron-updater：app-update.yml → 候选地址
// 回归点：Electron 包没有 SUFeedURL，全靠包内这份 yml 找出官方版本号。
// 这里钉住几种真实形态（Motrix / Notion / 洛雪 / Trae / 光鸭云盘）。

expectEqual(ElectronUpdater.feed(config: "provider: generic\nurl: https://dl.motrix.app/releases/\n")?.candidates,
            ["https://dl.motrix.app/releases/latest-mac.yml"], "generic：补 /latest-mac.yml，尾斜杠不叠加")

let notionYML = "provider: generic\nurl: 'https://desktop-release.notion-static.com'\nchannel: arm64\n"
expectEqual(ElectronUpdater.feed(config: notionYML)?.candidates,
            ["https://desktop-release.notion-static.com/latest-mac.yml",
             "https://desktop-release.notion-static.com/arm64-mac.yml"],
            "latest 优先、channel 兜底（Notion 没有 arm64-mac.yml，先试它会白等超时）")
expectEqual(ElectronUpdater.feed(config: "provider: generic\nurl: 'https://x.dev/a'\n")?.candidates,
            ["https://x.dev/a/latest-mac.yml"], "单引号 url 去掉引号")

let githubYML = "owner: lyswhut\nrepo: lx-music-desktop\nprovider: github\nupdaterCacheDirName: lx-music-desktop-updater\n"
expectEqual(ElectronUpdater.feed(config: githubYML)?.githubRepo, "lyswhut/lx-music-desktop",
            "github 型：只用 owner/repo，不走 yml")
expect(ElectronUpdater.feed(config: githubYML)?.candidates.isEmpty ?? false, "github 型不生成 yml 候选")

expect(ElectronUpdater.feed(config: "provider: custom\nurl: ''") == nil, "custom 型（Trae CN）没有可用地址")
expect(ElectronUpdater.feed(config: "provider: generic\nurl: ''\n") == nil, "url 为空 → 当作没有这个源")
expect(ElectronUpdater.feed(config: "provider: generic\nurl: https://updates.invalid/pc\n") == nil,
       "占位域名 updates.invalid（光鸭云盘）→ 不建必然失败的通道")
expect(ElectronUpdater.feed(config: "provider: generic\n") == nil, "没有 url 键")

// MARK: - latest-mac.yml：版本号与安装包

let canvaYML = """
version: 1.129.0
files:
  - url: Canva-1.129.0-cn-universal-mac.zip
    sha512: H08wXrmC4+8kXmk4vT6b4GogcVd0YF79BReYdEnofEWuV+ZytIplmQi8JIf3kZH2Xmzt7dSrvnONpgmCFgGitw==
    size: 225677977
  - url: Canva-1.129.0-cn-universal.dmg
releaseDate: '2026-11-19T08:12:03.412Z'
"""
expectEqual(ElectronUpdater.parse(latestMacYML: canvaYML)?.version, "1.129.0", "取顶格 version")
expectEqual(ElectronUpdater.parse(latestMacYML: canvaYML)?.fileName, "Canva-1.129.0-cn-universal.dmg",
            "安装包优先取 .dmg（不是 zip）")
expect(ElectronUpdater.parse(latestMacYML: canvaYML)?.releaseDate != nil, "releaseDate 带毫秒也能解")

// 幕布那种：地址失效后站点用 200 回一张 404 网页
expect(ElectronUpdater.parse(latestMacYML: "<!DOCTYPE html>\n<html lang=\"zh-CN\">\n") == nil,
       "HTML 页面不当作更新清单")

// 缩进里的 version 不能被认成顶层版本号
let nestedYML = "files:\n  - version: 9.9.9\nversion: 1.0.0\n"
expectEqual(ElectronUpdater.parse(latestMacYML: nestedYML)?.version, "1.0.0", "只认顶格 version")

expectEqual(ElectronUpdater.parse(latestMacYML: "version: \"7.44.1\"\n")?.version, "7.44.1",
            "带引号的版本号去引号")

// MARK: - electron 清单可信度
// 回归点：抖音直播伴侣包内的 app-update.yml 指向 tron-demo 通用更新服务，
// 那份 yml 写的是 1.0.2，App 本身 10.0.5 —— 主版本号脱节就当这份源不可信。

expect(Checker.plausible("1.129.0", vs: "1.129.0"), "同版本可信")
expect(Checker.plausible("2.0.0", vs: "1.9.0"), "跨一个大版本仍可信")
expect(!Checker.plausible("1.0.2", vs: "10.0.5"), "主版本号脱节（抖音直播伴侣）→ 不可信")
expect(Checker.plausible("2026.2.4", vs: "2026.2.3"), "日期式版本号照常比")
expect(Checker.plausible("abc", vs: "1.0"), "解析不出主版本号时不拦")

// MARK: - 排序：名称 / 最近使用 / 安装时间
// 回归点：早先有四档（多出 A→Z / Z→A），用户要求只留这三档。

expectEqual(SortMode.allCases.map(\.rawValue), ["name", "recent", "installed"],
            "三个选项，顺序就是菜单顺序")
expectEqual(SortMode.allCases.map(\.title), ["名称", "最近使用", "安装时间"], "菜单文案")
expect(SortMode(rawValue: "az") == nil, "已删掉的旧值解析为 nil，不会崩")

// 旧 state.json 里还可能存着 "az" / "za"：解出来要安静落到「名称」
var legacy = AppSettings()
legacy.sortOrder = "za"
let oldSort = try! JSONDecoder().decode(AppSettings.self,
                                        from: try! JSONEncoder().encode(legacy))
expectEqual(oldSort.sort, .name, "旧值 za → 回落到名称")
expectEqual(AppSettings().sort, .name, "没存过排序 → 默认名称")

// 「最近使用」时间来自 Spotlight。显示名和它是一次查询取出来的，别把名字带偏。
if FileManager.default.fileExists(atPath: compressor) {
    expectEqual(Scanner.spotlightInfo(compressor).name, "Compressor",
                "合并查询（名字 + 最近使用）仍取到 Finder 名")
}
expect(Scanner.lastUsedMap(paths: ["/Applications/一定不存在的 App.app"]).isEmpty,
       "Spotlight 查不到日期 → 不进结果，排序时自然落到末尾")
let sentryPath = "/Applications/Sentry.app"
if FileManager.default.fileExists(atPath: sentryPath) {
    expect(Scanner.lastUsedMap(paths: [sentryPath])[sentryPath] != nil,
           "刚启动过的 App 能查到最近使用时间")
}

// MARK: - 外观：自动 / 浅色 / 深色
// 回归点：外观要跟着系统默认走（Apple 的常规做法），手动指定的值要能存能解；
// 旧 state.json 没有这个键、或者存着以后删掉的值，都得安静落到「自动」。

expectEqual(AppAppearance.allCases.map(\.rawValue), ["system", "light", "dark"],
            "三个选项，顺序就是分段控件的顺序")
expectEqual(AppAppearance.allCases.map(\.title), ["自动", "浅色", "深色"], "分段控件文案")
expect(AppAppearance(rawValue: "system")?.nsAppearance == nil,
       "自动 = 不设 NSApp.appearance，交回系统")
expectEqual(AppAppearance(rawValue: "dark")?.nsAppearance?.name, .darkAqua, "深色 → darkAqua")
expectEqual(AppAppearance(rawValue: "light")?.nsAppearance?.name, .aqua, "浅色 → aqua")

expectEqual(AppSettings().appearanceMode, .system, "没存过外观 → 默认自动")

var darkSettings = AppSettings()
darkSettings.appearance = "dark"
let decodedDark = try! JSONDecoder().decode(AppSettings.self,
                                           from: try! JSONEncoder().encode(darkSettings))
expectEqual(decodedDark.appearanceMode, .dark, "存过的深色能存能解")

var bogusSettings = AppSettings()
bogusSettings.appearance = "sepia"   // 将来改了枚举，老配置不能把整份设置带崩
let decodedBogus = try! JSONDecoder().decode(AppSettings.self,
                                            from: try! JSONEncoder().encode(bogusSettings))
expectEqual(decodedBogus.appearanceMode, .system, "不认识的外观值 → 回落到自动")

// MARK: - 厂商规则：MindNode 发布说明页 / PastePal 的已知 appcast
// 两个都是「包内查不到更新源」的典型：SUFeedURL 空、官网 appcast 失效。
// MindNode 只能从发布说明页的时间轴取版本号。

let mindNodeHTML = """
<li id="2026.7.2" class="releasesTimeline__release "><h2 class="releasesTimeline__version"><time dateTime="2026-11-10">2026.7.2</time></h2>
<li id="2026.7.1" class="releasesTimeline__release "><h2 class="releasesTimeline__version"><time dateTime="2026-10-28">2026.7.1</time></h2>
<li id="2026.6.2" class="releasesTimeline__release "><h2 class="releasesTimeline__version"><time dateTime="2026-09-30">2026.6.2</time></h2>
"""
expectEqual(Rules.mindNodeVersion(in: mindNodeHTML), "2026.7.2", "取时间轴里最大的版本号")
expect(Rules.mindNodeVersion(in: "<html><body>404 Page not found</body></html>") == nil,
       "页面上没有版本号 → nil，交给下一层，别瞎猜")
expectEqual(Rules.mindNodeVersion(in: #"<h2 class="releasesTimeline__version"><time>2026.10</time></h2>"#),
            "2026.10", "两位数月份照常比大小")

// MARK: - 商店版 djay：官网发布说明交叉核对（iTunes lookup 滞后）
// 2026-12-02：官网已发 6.0，十个区的 lookup 全还停在 5.6.11。
let djayNotesHTML = """
<li id="6.0" class="tw:mb-5 tw:releases tw:border-b tw:border-gray-200 tw:pb-5">
<div>December 01, 2026</div><h4>djay Pro 6.0</h4>
<li id="5.6.11" class="tw:mb-5 tw:releases tw:border-b tw:border-gray-200 tw:pb-5">
<div>November 10, 2026</div><h4>djay Pro 5.6.11</h4>
"""
expectEqual(Checker.releaseNotesVersion(in: djayNotesHTML), "6.0", "官网发布页取最大版本号")
expect(Checker.releaseNotesVersion(in: "<html><body>404 Page not found</body></html>") == nil,
       "页面改版 / 打不开时不猜版本号，保留商店结果")
expect(Checker.releaseNotesVersion(in: #"<li id="5.6.11" class="tw:releases">"#) == "5.6.11",
       "只有旧条目时也照常取到（不会误判为更新）")
expectEqual(KnownMASReleaseNotes.page(for: "com.algoriddim.djay-iphone-free"),
            "https://www.algoriddim.com/djay-pro-mac/releasenotes", "djay 官网发布页白名单")
expect(KnownMASReleaseNotes.page(for: "com.tencent.qq") == nil,
       "白名单外的商店 App 不拿官网号核对，避免误报")
expect(KnownMASReleaseNotes.page(for: nil) == nil, "没有 bundle id 也不崩")

// MARK: - 通用 App（iosUniversal）取 Mac 侧版本号：不再人工登记 iOS 专属号
// Apple 的 lookup 和 lookup&entity=desktopSoftware 给两个号：
// 前者 iOS 侧（APTV 1.5.15 / djay 5.6.11 / PastePal 2.17.1），
// 后者 Mac 侧（1.5.12 / 6.0.2 / 2.22.7）。以前靠人工登记哪个号是 iOS 专属，
// 永远追不上；现在直接解析 Mac 端点那条，从根上消除假更新。
func fakeStoreJSON(_ version: String, features: [String]?, kind: String = "software") -> [String: Any] {
    var first: [String: Any] = ["version": version, "kind": kind,
                                "trackViewUrl": "https://apps.apple.com/cn/app/x/id1"]
    if let features { first["features"] = features }
    return ["resultCount": 1, "results": [first]]
}
let aptvIOS = Checker.parseStoreRecord(fakeStoreJSON("1.5.15", features: ["iosUniversal"]))
let aptvMac = Checker.parseStoreRecord(fakeStoreJSON("1.5.12", features: ["iosUniversal"]))
expect(aptvIOS?.version == "1.5.15" && aptvIOS?.isUniversal == true && aptvIOS?.isMacRecord == true,
       "主端点解析：APTV iOS 号 1.5.15，标记为通用 App")
expect(aptvMac?.version == "1.5.12",
       "Mac 端点解析：同一 App 拿到 Mac 侧 1.5.12，跟本机一致就不会误报")
let djayMain = Checker.parseStoreRecord(fakeStoreJSON("5.6.11", features: ["iosUniversal"]))
let djayMac = Checker.parseStoreRecord(fakeStoreJSON("6.0.2", features: ["iosUniversal"]))
expect(djayMain?.version == "5.6.11" && djayMac?.version == "6.0.2",
       "djay：主端点滞后 5.6.11，Mac 端点 6.0.2 —— 换端点后不再需要官网交叉核对")
expect(Checker.parseStoreRecord(fakeStoreJSON("7.0.5", features: nil, kind: "mac-software"))?.isUniversal == false,
       "原生 Mac 软件（QQ kind=mac-software）不标通用，不会多查一次 Mac 端点")
expect(Checker.parseStoreRecord(fakeStoreJSON("2.17.1", features: ["iosUniversal"]))?.isMacRecord == true,
       "PastePal 这类通用 App 仍算 Mac 记录，可走商店兜底")
expect(Checker.parseStoreRecord(fakeStoreJSON("1.2.3", features: ["iosUniversal"], kind: "mac-software"))?.isUniversal == true,
       "kind=mac-software 但带 iosUniversal 也照通用处理")
expect(Checker.parseStoreRecord(["resultCount": 0, "results": []]) == nil, "查不到记录返回 nil")
expect(Checker.parseStoreRecord(nil) == nil, "网络返回 nil 也不崩")
expect(Checker.parseStoreRecord(["resultCount": 1, "results": [["kind": "software"]]]) == nil,
       "记录没有 version 不当成有效结果")
// 内置兜底和 JSON 是两条独立加载路径：测试二进制没有 bundle，只走兜底。
// 这里再直接读一次 JSON，确认旧的 iOS 专属号表已从装机资源里彻底移除。
if let data = FileManager.default.contents(atPath: "Resources/known-apps.json"),
   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
    expect(obj["storeIOSOnlyBump"] == nil,
           "known-apps.json 不再有 storeIOSOnlyBump（改从 Mac 端点取号，不用人工登记）")
} else {
    print("SKIP  找不到 Resources/known-apps.json（不在仓库根目录跑？）")
}

// PastePal 的 feed 写在 SparkleService 代码里，Info.plist 没有 SUFeedURL
expectEqual(KnownAppcasts.feed(forBundleId: "com.onmyway133.PastePal"),
            "https://raw.githubusercontent.com/onmyway133/archives/master/PastePal.xml",
            "PastePal 用已知 appcast 补位")
expect(KnownAppcasts.feed(forBundleId: "com.example.nothing") == nil,
       "表里没有的 bundle id 不给地址")
expect(KnownAppcasts.feed(forBundleId: nil) == nil, "没有 bundle id 也不崩")

// MARK: - 商店兜底：不是商店装的，但商店里也有同一个 App
// 回归点：PastePal 的 appcast 挂在 raw.githubusercontent.com 上，国内时不时 TLS 失败，
// 一失败整条就变「检测失败」。商店里也有 PastePal（bundle id 相同），可以拿来兜一层。
// 但商店版落后（2.17.0 / 独立版 2.22.4），所以它只能当兜底、不能抢第一顺位。

expect(KnownAppStore.mode(forBundleId: "com.ideasoncanvas.mindnode") == .preferred,
       "MindNode：商店版和独立版同一套 2026.x 编号 → 商店优先")
expect(KnownAppStore.mode(forBundleId: "com.onmyway133.PastePal") == .fallback,
       "PastePal：商店版落后于独立版 → 只当兜底")
// Telegram 的 com.tdesktop.Telegram 不在 App Store（cn/us/jp 三个区 lookup 都是 0 条），
// 商店里的 Telegram 是另一款产品（ru.keepcoder.Telegram 原生版 13.x），不能拿来比。
expect(KnownAppStore.mode(forBundleId: "com.tdesktop.Telegram") == nil,
       "Telegram Desktop：商店里没有这个包，不接商店")
expect(KnownAppStore.mode(forBundleId: nil) == nil, "没有 bundle id 也不崩")

let pastePalStore = Checker.StoreRecord(version: "2.17.0", page: "https://apps.apple.com/cn/app/id1503446680",
                                        seller: "https://pastepal.app", release: nil, notes: nil,
                                        isMacRecord: true)
let behind = Checker.storeFallbackOutcome(pastePalStore, current: "2.22.4", build: "245", allowBeta: false)
expectEqual(behind.status, CheckStatus.upToDate, "商店版比本机旧 → 已是最新（不报假更新）")
expect(behind.note?.hasPrefix("App Store 上的是 2.17.0") == true, "说明商店版落后，别让人以为漏了更新")

let sameStore = Checker.StoreRecord(version: "2026.7.2", page: nil, seller: nil, release: nil, notes: nil,
                                    isMacRecord: true)
expectEqual(Checker.storeFallbackOutcome(sameStore, current: "2026.7.2", build: "632", allowBeta: false).status,
            CheckStatus.upToDate, "版本相同 → 已是最新")

let newerStore = Checker.StoreRecord(version: "2.23.0", page: nil, seller: nil, release: nil, notes: nil,
                                     isMacRecord: true)
let newer = Checker.storeFallbackOutcome(newerStore, current: "2.22.4", build: "245", allowBeta: false)
expectEqual(newer.status, CheckStatus.updateAvailable, "商店版更新 → 提示更新")
expect(newer.note?.hasPrefix("版本号来自 App Store") == true, "说清版本号是从商店拿的")

let betaStore = Checker.StoreRecord(version: "3.0.0-beta.1", page: nil, seller: nil, release: nil, notes: nil,
                                    isMacRecord: true)
let suppressed = Checker.storeFallbackOutcome(betaStore, current: "2.22.4", build: "245", allowBeta: false)
expectEqual(suppressed.status, CheckStatus.upToDate, "默认只跟正式版比：商店里是 beta 就不提示")
expect(suppressed.suppressedBeta, "压下去时打标记，切开关时能重查")

// 编号体系差太远（换过产品线、或商店里那条是别的商品）：宁可不给源，也别报假更新
expect(!Checker.plausible("13.1.0", vs: "7.4.4"), "商店里另一款产品的版本号（Telegram 原生版 13.x）→ 不可信")

// MARK: - 版本号尾巴上的括号构建号（Dia）
// 回归点：Dia 的 appcast 写的是 shortVersionString="1.58.0 (91297)"，本机是 1.58.0。
// 整串拿去比就是「1.58.0 (91297) 比 1.58.0 新」，装到最新了还天天挂一个「可更新」。

let dia = splitTrailingBuild("1.58.0 (91297)")
expectEqual(dia.version, "1.58.0", "括号构建号拆出去，版本号只留 1.58.0")
expectEqual(dia.build, "91297", "括号里那串当构建号")
expectEqual(splitTrailingBuild("1.58.0（91297）").version, "1.58.0", "全角括号一样拆")
expectEqual(splitTrailingBuild("1.58.0").build, nil, "没有括号 → 没有构建号")
expectEqual(splitTrailingBuild("2.0 (Beta)").version, "2.0 (Beta)", "括号里是文字标签（Beta）→ 原样保留")
expectEqual(splitTrailingBuild("1.0 (Universal)").build, nil, "括号里是 Universal → 不算构建号")
expectEqual(splitTrailingBuild(" (91297)").build, nil, "只有括号没有版本号 → 不当版本号拆")

expect(Ver.isNewer("1.58.0 (91297)", than: "1.58.0"), "没拆之前确实会误判成更新（这就是那个 bug）")
expect(!Ver.isNewer(dia.version, than: "1.58.0"), "拆完之后 1.58.0 对 1.58.0 就是同一个版本")
expect(sameBuild("91297", "91297"), "源里的构建号跟本机一致 → 装的就是这个包")
expect(!sameBuild("91298", "91297"), "构建号不同 → 不是同一个包")
expect(!sameBuild(nil, "91297"), "源里没给构建号 → 不比")

// MARK: - 超长数字段：Int 溢出后静默按 0 比，会把新版本判成旧版本
let huge = "99999999999999999999999999"
let hugePlus = "99999999999999999999999998"
expect(Ver.isNewer("1.0." + huge, than: "1.0." + hugePlus),
       "超过 Int 范围的数字段按位数/字典序比，不再溢出成 0")
expect(!Ver.isNewer("1.0." + hugePlus, than: "1.0." + huge), "反过来不成立")
expect(Ver.compare("1.0.000000000000000000001", "1.0.1") == .orderedSame,
       "前导零不影响：超长串去零后就是 1")
// 全角数字 not an ASCII digit: 不当数字比，避免两种写法被当成同一段
expect(Ver.compare("１.0", "1.0") != .orderedSame, "全角数字按文本段处理，不与 ASCII 数字混为一谈")

// MARK: - 自更新断电残局：主包缺失 + 备份在才恢复，正常状态不碰
do {
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("sentry-recovery-test-\(UUID().uuidString.prefix(8))")
    let updateDir = tmp.appendingPathComponent("Update", isDirectory: true)
    try? FileManager.default.createDirectory(at: updateDir, withIntermediateDirectories: true)
    let appPath = tmp.appendingPathComponent("Sentry.app").path
    var exists: [String: Bool] = [:]
    let fakeExists: (String) -> Bool = { exists[$0] ?? false }

    // 主包在 → 即使有备份也不动（正常状态）
    exists[appPath] = true
    exists[updateDir.appendingPathComponent("Sentry-backup.app").path] = true
    expect(UpdateRecovery.backupToRestore(appPath: appPath, updateDir: updateDir,
                                          fileExists: fakeExists) == nil,
           "主包还在时不碰备份")

    // 主包没了 + ASCII 备份名在 → 认出来
    exists[appPath] = false
    let asciiBackup = updateDir.appendingPathComponent("Sentry-backup.app")
    expect(UpdateRecovery.backupToRestore(appPath: appPath, updateDir: updateDir,
                                          fileExists: fakeExists) == asciiBackup,
           "主包缺失时认出 ASCII 备份名")

    // 历史中文/英文备份名也认（老用户残局）
    exists[asciiBackup.path] = false
    let zhBackup = updateDir.appendingPathComponent("旧版备份.app")
    exists[zhBackup.path] = true
    expect(UpdateRecovery.backupToRestore(appPath: appPath, updateDir: updateDir,
                                          fileExists: fakeExists) == zhBackup,
           "历史中文备份名也认")
    exists[zhBackup.path] = false
    let enBackup = updateDir.appendingPathComponent("Old backup.app")
    exists[enBackup.path] = true
    expect(UpdateRecovery.backupToRestore(appPath: appPath, updateDir: updateDir,
                                          fileExists: fakeExists) == enBackup,
           "历史英文备份名也认")

    // 主包没了、啥备份也没有 → 不动（不是断电残局）
    exists[enBackup.path] = false
    expect(UpdateRecovery.backupToRestore(appPath: appPath, updateDir: updateDir,
                                          fileExists: fakeExists) == nil,
           "没有备份就不猜、不动")
    try? FileManager.default.removeItem(at: tmp)
}

// 真喂一段 Dia 的 appcast，解析出来要能直接用于比较
let diaXML = """
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <item>
      <title>New Version Available</title>
      <version xmlns="http://www.andymatuschak.org/xml-namespaces/sparkle">91297</version>
      <shortVersionString xmlns="http://www.andymatuschak.org/xml-namespaces/sparkle">1.58.0 (91297)</shortVersionString>
      <enclosure url="https://releases.diabrowser.com/release/Dia-1.58.0-91297.zip"
        sparkle:version="91297" sparkle:shortVersionString="1.58.0 (91297)" length="1" type="application/octet-stream"/>
      <deltas xmlns="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <enclosure url="https://releases.diabrowser.com/release/Dia-from-90935-to-91297.delta"
          sparkle:deltaFrom="90935" length="1" type="application/octet-stream"/>
        <enclosure url="https://releases.diabrowser.com/release/Dia-from-90792-to-91297.delta"
          sparkle:deltaFrom="90792" length="1" type="application/octet-stream"/>
      </deltas>
    </item>
  </channel>
</rss>
"""
let diaItems = AppcastParser().parse(Data(diaXML.utf8))
expectEqual(diaItems.first?.marketingVersion, "1.58.0", "解析出的营销版本号不含括号构建号")
expectEqual(diaItems.first?.marketingBuild, "91297", "括号里的构建号单独留着")
expectEqual(diaItems.first?.buildVersion, "91297", "sparkle:version 仍是构建号")
// 回归点：<deltas> 里的增量包也挂在 enclosure 上、还排在后面，以前会把完整包覆盖掉，
// Dia 的「更新」点下去下一个 .delta（差分补丁，单独装不上）。
expect(diaItems.first?.enclosure?.hasSuffix(".zip") == true,
       "下载地址取完整包（.zip），不被后面的 .delta 增量包覆盖")

// MARK: - beta 通道 / 版本号必须能被认出来（2026-11-23「关了开关还报测试版」）
// MacMix 的 appcast 首条是 beta：既有 <sparkle:channel>beta</sparkle:channel>，
// shortVersionString 也写着 "2.3.8 Beta 1"。两个信号都得能识别，
// 否则 allowBeta=false 时 sparkle() 会把它当正式版推出去。
let betaXML = """
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <item>
      <title>MacMix 2.3.8 Beta 1</title>
      <sparkle:version>35</sparkle:version>
      <sparkle:shortVersionString>2.3.8 Beta 1</sparkle:shortVersionString>
      <sparkle:channel>beta</sparkle:channel>
      <sparkle:minimumSystemVersion>14.4</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/ljmng7/MacMix/releases/download/v2.3.8-beta.1/MacMix-beta.dmg"
        sparkle:version="35" length="1" type="application/octet-stream"/>
    </item>
    <item>
      <title>MacMix 2.3.7</title>
      <sparkle:version>34</sparkle:version>
      <sparkle:shortVersionString>2.3.7</sparkle:shortVersionString>
      <enclosure url="https://github.com/ljmng7/MacMix/releases/download/v2.3.7/MacMix.dmg"
        sparkle:version="34" length="1" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
"""
let betaItems = AppcastParser().parse(Data(betaXML.utf8))
expectEqual(betaItems.count, 2, "MacMix appcast 解析出两条")
expectEqual(betaItems.first?.channel, "beta", "beta 通道标记被读到")
expectEqual(betaItems.first?.marketingVersion, "2.3.8 Beta 1", "beta 版本号完整保留（没被当成构建号拆掉）")
expect(isPrereleaseVersion(betaItems.first?.marketingVersion ?? ""), "2.3.8 Beta 1 判为测试版")
expect(!isPrereleaseVersion(betaItems[1].marketingVersion ?? ""), "2.3.7 正式版不误判")

// MARK: - 实测沉淀：网络超时不能调回 8 秒
// 开发笔记：CleanShot X 的 appcast 实测要 10 秒。8 秒时它稳定被误报成「更新源超时」，
// 全量扫描失败数 13；改 15 秒后降到 1（剩下那条是 Luminar Neo 本身 DNS 不通）。
// 锁住这个数字，免得以后有人「优化速度」把它改小，误报又回来。
expect(Net.requestTimeout == 15, "请求超时 15 秒：8 秒会误判 CleanShot X 这类慢源")

// MARK: - 本地化：固定跟随系统 + 中文回退
// 测试程序 Bundle 里没有 en.lproj，L() 必须原样返回中文 key（绝不返回空串或 key 乱码）
expect(L("重新扫描") == "重新扫描", "中文模式 / 查不到表时原样返回中文")
expect(String(format: L("版本 %@"), "1.6.1") == "版本 1.6.1", "插值文案中文回退正常")

// MARK: - 系统版本判断不能跟系统语言走
// 曾经解析 ProcessInfo.operatingSystemVersionString：中文系统上它返回
// 「版本27.3（版号26C5056a）」，截出来的字符串跟 appcast 的 "14.4" 一比被判成
// 「本机系统更低」，中文系统上一批 App 全被误报「版本要求比本机系统更高」。
// 现在取结构化版本号（纯数字），跟语言无关。
expect(systemSatisfies("14.4", os: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)),
       "macOS 27.3 满足 14.4 的要求（中文系统也不会被判低）")
expect(systemSatisfies("26.0", os: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)),
       "macOS 27.3 满足 26.0 的要求")
expect(!systemSatisfies("28.0", os: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)),
       "要求 28.0 时 macOS 27.3 确实不满足（真该拦的还要拦住）")
expect(systemSatisfies(nil, os: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)),
       "源里没写最低系统要求 → 一律放行")

// MARK: - 检测硬超时：一个卡住的请求不能拖死整轮
// 真实场景：挂着本地代理/隧道时，连接建好了但数据一直不来 —— 这种状态不一定触发
// URLSession 的 15 秒超时，请求能挂好几分钟。以前是「所有任务回来才算这一轮结束」，
// 一条挂住，进度条就永远停在最后一格（用户看到「卡在 95%」）。
// 这里锁住机制本身：快任务用自己的结果；慢任务到点被放弃，不等它。
let fastOutcome = await TaskDeadline.race(seconds: 2, onTimeout: { "timeout" }) { "done" }
expectEqual(fastOutcome, "done", "没超时的任务用自己的结果收场")

let deadlineStart = Date()
let slowOutcome = await TaskDeadline.race(seconds: 0.2, onTimeout: { "timeout" }) {
    try? await Task.sleep(nanoseconds: 5_000_000_000)
    return "done"
}
let deadlineElapsed = Date().timeIntervalSince(deadlineStart)
expectEqual(slowOutcome, "timeout", "卡住的任务到点被放弃，返回兜底结果")
expect(deadlineElapsed < 2, "超时立刻收场，不等那个 5 秒的任务（实测 \(String(format: "%.2f", deadlineElapsed)) 秒）")
expect(TaskDeadline.checkSeconds == 40, "单条检测硬上限 40 秒：单请求 15 + 镜像兜底 15，再留 10 秒余量")

// 快任务收场后，那个 40 秒定时器仍会到期。以前无条件先算 onTimeout()，
// 一轮 123 个 App 就白构造 123 次兜底结果；以后给 onTimeout 加副作用更会被凭空触发。
// 现在只有 continuation 还在（任务真没回来）才构造兜底：这里等定时器过后再查计数器。
final class TimeoutCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
}
let timeoutCalls = TimeoutCallCounter()
let quickOutcome = await TaskDeadline.race(seconds: 0.3, onTimeout: {
    timeoutCalls.bump()
    return "timeout"
}) { "done" }
expectEqual(quickOutcome, "done", "快任务用自己的结果收场（等待定时器前）")
try? await Task.sleep(nanoseconds: 700_000_000)  // 等过 0.3 秒的定时器
expect(timeoutCalls.count == 0, "任务成功后定时器到期也不构造兜底（实测调用 \(timeoutCalls.count) 次）")

// MARK: - Hex：官网 softwareVersion 优先于滞后的 Homebrew cask
let hexApp = InstalledApp(id: "anomaly.hex", name: "Hex", path: "/Applications/Hex.app",
                          bundleId: "anomaly.hex", version: "3.6.1", build: "",
                          sparkleFeed: nil, electronFeed: nil, isAppStore: false, isBeta: false,
                          installedAt: nil, lastUsedAt: nil)
expect(Rules.match(hexApp) != nil, "Hex 命中厂商规则，不再落到滞后的 cask 源")
let hexOther = InstalledApp(id: "com.example.other", name: "Other", path: "/Applications/Other.app",
                            bundleId: "com.example.other", version: "1.0", build: "",
                            sparkleFeed: nil, electronFeed: nil, isAppStore: false, isBeta: false,
                            installedAt: nil, lastUsedAt: nil)
expect(Rules.all.first { $0.matches(hexApp) }?.matches(hexOther) != true,
       "Hex 那条规则不会误命中别的 App")

// 官网页面实测片段（2026-12-08）：JSON-LD 里只有一处 softwareVersion
let hexHTML = """
<html><head><script type="application/ld+json">
{"@context":"https://schema.org","softwareVersion": "3.7.0","name":"Hex"}
</script></head><body>Hex</body></html>
"""
let hexVersions = Rules.versions(in: hexHTML, pattern: Rules.hexVersionPattern)
expect(hexVersions == ["3.7.0"], "Hex 官网 softwareVersion 抓到 3.7.0（实测 \(hexVersions)）")
expect(Rules.versions(in: "<p>version 3.6.1</p>", pattern: Rules.hexVersionPattern).isEmpty,
       "没有 softwareVersion 字段时不抓普通文本里的版本号")
expect(Rules.versions(in: """
{"softwareVersion": "3.6.1"} {"softwareVersion": "3.7.0"}
""", pattern: Rules.hexVersionPattern) == ["3.6.1", "3.7.0"],
       "多处字段时逐个抓出，交给 pageRegex 取最大的")

// MARK: - Sketch：官网 updates 标题优先于有 2 小时缓存的 cask
let sketchApp = InstalledApp(id: "com.bohemiancoding.sketch3", name: "Sketch",
                             path: "/Applications/Sketch.app",
                             bundleId: "com.bohemiancoding.sketch3", version: "2026.4.1", build: "",
                             sparkleFeed: nil, electronFeed: nil, isAppStore: false, isBeta: false,
                             installedAt: nil, lastUsedAt: nil)
expect(Rules.match(sketchApp) != nil, "Sketch 命中厂商规则，不再落到滞后的 cask 源")
expect(Rules.all.first { $0.matches(sketchApp) }?.matches(hexApp) != true,
       "Sketch 那条规则不会误命中 Hex")

// 官网实测片段（2026-12-09）：版本在 detail__title 这个 h2 里，正文还有别的版本号不能抓
let sketchHTML = """
<html><h2 class="detail__title">2026.4.2</h2>
<h2 class="detail__title">2026.4.1</h2>
<h2 class="detail__title">Ghent (2026.4)</h2>
<p>2026.4.0 是正文里的号，不该抓</p></html>
"""
let sketchVersions = Rules.versions(in: sketchHTML, pattern: Rules.sketchVersionPattern)
expect(sketchVersions == ["2026.4.2", "2026.4.1"],
       "Sketch 只抓 detail__title 里的三段版本号（实测 \(sketchVersions)）")
expect(Rules.versions(in: "<h2 class=\"other\">2026.4.2</h2>", pattern: Rules.sketchVersionPattern).isEmpty,
       "别的 h2 class 不误抓")

// MARK: - Obsidian asar 热更新版本（Info.plist 停留在安装程序版本，运行版本在用户目录）

expectEqual(Scanner.newestObsidianAsarVersion(in: ["obsidian-1.16.2.asar"]), "1.16.2",
            "认出热更新包 obsidian-1.16.2.asar 的版本")
expectEqual(Scanner.newestObsidianAsarVersion(in: ["obsidian-1.15.1.asar", "obsidian-1.16.2.asar", "obsidian-1.14.5.asar"]),
            "1.16.2", "多份 asar 残留时取版本最大的")
expectEqual(Scanner.newestObsidianAsarVersion(in: ["obsidian.json", "obsidian-1.16.2.asar", "obsidian-backup.asar", "other-9.9.9.asar"]),
            "1.16.2", "无关文件和非版本包名不干扰")
expectEqual(Scanner.newestObsidianAsarVersion(in: ["obsidian.json", "obsidian.log"]), nil,
            "没有热更新包时返回 nil，继续用 Info.plist 版本")
expect(Ver.isNewer("1.16.2", than: "1.15.1"), "热更新版本 1.16.2 比安装包 1.15.1 新")

// MARK: - 用户扫描看门狗：漏复位 / 底层挂死时强制收场

let watchdogLimit: TimeInterval = 300
expect(!ScanWatchdog.shouldReset(userScanning: false, scanning: false, checking: false,
                                 pendingUserScan: false, elapsed: 999, hardLimit: watchdogLimit),
       "没在用户扫描时不复位")
expect(!ScanWatchdog.shouldReset(userScanning: true, scanning: true, checking: false,
                                 pendingUserScan: false, elapsed: 1, hardLimit: watchdogLimit),
       "正在扫盘时不误判")
expect(!ScanWatchdog.shouldReset(userScanning: true, scanning: false, checking: true,
                                 pendingUserScan: false, elapsed: 10, hardLimit: watchdogLimit),
       "正在检测时不误判")
expect(!ScanWatchdog.shouldReset(userScanning: true, scanning: false, checking: false,
                                 pendingUserScan: true, elapsed: 1, hardLimit: watchdogLimit),
       "有排队补跑时不误判")
expect(ScanWatchdog.shouldReset(userScanning: true, scanning: false, checking: false,
                                pendingUserScan: false, elapsed: 0.5, hardLimit: watchdogLimit),
       "动画亮着但底层全空=漏复位，立刻收场")
expect(!ScanWatchdog.shouldReset(userScanning: true, scanning: false, checking: true,
                                 pendingUserScan: false, elapsed: 299, hardLimit: watchdogLimit),
       "检测未到 5 分钟绝对上限不强制中断")
expect(ScanWatchdog.shouldReset(userScanning: true, scanning: false, checking: true,
                                pendingUserScan: false, elapsed: 300, hardLimit: watchdogLimit),
       "底层任务挂死超过 5 分钟强制收场")

// MARK: -

if failures > 0 {
    print("\n\(failures) 个用例失败")
    exit(1)
}
print("\n全部通过")
