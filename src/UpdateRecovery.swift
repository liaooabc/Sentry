import Foundation

/// 自更新断电残局的自愈逻辑。
///
/// 替换脚本的步骤是「备份旧包 → 放新包 → 重新打开」。如果在「旧包已经挪到备份、
/// 新包还没放好」之间断电或强杀，主 App 就不存在了，回滚代码没机会跑。
/// 这里的恢复只认「主包缺失 + 备份在」这个明确残局，正常状态一个字节都不碰。
enum UpdateRecovery {
    /// 备份目录的名字候选。历史上用 L("旧版备份.app") 生成，英文系统会写成
    /// "Old backup.app"，所以两种语言的名字都得认；另外将来会固定用 ASCII 名。
    static let backupNames = ["旧版备份.app", "Old backup.app", "Sentry-backup.app"]

    /// 找到可恢复的备份路径：主包还在 → nil；主包没了、备份候选存在 → 返回备份 URL。
    /// 拆成纯查询是为了能单测（不真的动文件）。
    static func backupToRestore(appPath: String, updateDir: URL,
                                fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        guard !fileExists(appPath) else { return nil }
        for name in backupNames {
            let candidate = updateDir.appendingPathComponent(name)
            if fileExists(candidate.path) { return candidate }
        }
        return nil
    }

    /// 把备份移回主包位置。返回是否真的恢复了。
    @discardableResult
    static func restore(appPath: String, updateDir: URL) -> Bool {
        guard let backup = backupToRestore(appPath: appPath, updateDir: updateDir) else { return false }
        let fm = FileManager.default
        let app = URL(fileURLWithPath: appPath)
        try? fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fm.moveItem(at: backup, to: app)
            return true
        } catch {
            return false
        }
    }
}
