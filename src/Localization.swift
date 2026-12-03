import Foundation

/// 界面语言固定跟随系统：系统首选语言 zh 开头用中文，其余用英文。
/// 之前做过手动切换按钮，但面板当前页无法即时重绘（要返回一次才变），
/// 而系统语言本来就已经决定了用哪种语言，手动切换意义不大，所以整个移除。
/// 保持「无状态纯函数」：L() 只依赖 Locale / bundle 文件，任意线程调用都安全。
enum Localization {
    /// 实际生效语言。跟随系统首选语言：zh 开头用中文，其余用英文。
    static var effective: String {
        let pref = Locale.preferredLanguages.first?.lowercased() ?? ""
        return pref.hasPrefix("zh") ? "zh" : "en"
    }

    /// 清掉早期版本手动切换语言留下的 UserDefaults 值。
    /// 语言已经不再读它，但残留值留着没意义，启动时清一次。
    static func discardLegacyLanguageOverride() {
        UserDefaults.standard.removeObject(forKey: "sentry.appLanguage")
    }

    /// 英文模式且 bundle 里有 en.lproj 时查表，否则原样返回中文 key。
    /// 所以中文界面完全不走查表，行为与改造前逐字一致。
    static func localized(_ key: String) -> String {
        guard effective == "en",
              let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
              let bundle = Bundle(path: path)
        else { return key }
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }
}

/// 全工程的文案入口。用法：
///   L("重新扫描")
///   String(format: L("版本 %@"), version)
/// 中文原文本身就是 key，中文界面零风险；英文只在 en.lproj/Localizable.strings 里查。
@inline(__always)
func L(_ key: String) -> String { Localization.localized(key) }
