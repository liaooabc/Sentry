import AppKit
import Combine
import Foundation

/// 「Sentry」自己的更新。别人的 App 更新靠检测源，它自己的更新靠 GitHub Release：
/// 仓库的 latest release 就是唯一可信来源，tag 是版本号，assets 里是 DMG。
///
/// 装新版的做法（Sparkle 那套的精简版）：下载 DMG → 挂载 → 校验包 → ditto 到暂存区 →
/// 交给一个小 shell 脚本，等本进程退出后「备份旧包 → 放新包 → 重新打开」，失败就回滚。
/// 不自己覆盖正在运行的包：那样最容易留下一个半新半旧、一开就崩的 App。
@MainActor
final class SelfUpdater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(version: String, downloadURL: String, pageURL: String, hasDMG: Bool)
        case downloading(version: String, progress: Double)
        case installing(version: String)
        case failed(String)
    }

    static let repo = "liaooabc/Sentry"
    /// 改名前的旧 bundle id。允许旧用户从「更新雷达」直接更新到 Sentry，
    /// 校验时不因 bundle id 变了而拒绝。
    nonisolated static let legacyBundleIDs: Set<String> = ["com.hushixiong.updateradar"]

    @Published private(set) var phase: Phase = .idle
    private var lastChecked: Date?
    /// 这次「有新版本」对应的 DMG 校验和（GitHub Release 的 assets[].digest，形如 sha256:…）
    private var pendingDigest: String?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    var isChecking: Bool { phase == .checking }
    var isBusy: Bool {
        switch phase {
        case .downloading, .installing: return true
        default: return false
        }
    }

    /// 启动时、以及每 24 小时一次：距上次检查不到一天就不打扰
    func checkIfStale() {
        // 断电残局兜底：脚本被强杀时它自己的自愈没机会跑，
        // 这里在主程序启动时再扫一次（主包缺失 + 备份在才动）。
        if UpdateRecovery.restore(appPath: Bundle.main.bundlePath,
                                  updateDir: SentrySupportDir.appendingPathComponent("Update", isDirectory: true)) {
            // 恢复的是旧包，版本检查按本机当前版本来，不打断用户
            return
        }
        if let last = lastChecked, Date().timeIntervalSince(last) < 24 * 3600 {
            maybeAutoInstall()
            return
        }
        check()
    }

    func check() {
        guard !isChecking, !isBusy else { return }
        phase = .checking
        Task { [weak self] in
            // 自更新要拿 assets（DMG 下载地址 + sha256 校验和），必须走 API 取完整 release，
            // 不能走默认那条只返回 tag 的网页跳转捷径，否则 hasDMG 误判成 false、按钮退化成「下载」跳浏览器。
            let result = await Net.githubLatestRelease(Self.repo, needAssets: true)
            guard let self else { return }
            self.lastChecked = Date()

            switch result {
            case .failure(let err):
                self.phase = .failed(err.isRateLimited ? L("GitHub 接口被限流，稍后再试") : String(format: L("检查失败（HTTP %d）"), err.status))
            case .success(let object):
                guard let object, let tag = object["tag_name"] as? String else {
                    self.phase = .failed(L("检查失败（拿不到发布信息）"))
                    return
                }
                let latest = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
                let page = object["html_url"] as? String ?? "https://github.com/\(Self.repo)/releases/latest"
                let assets = object["assets"] as? [[String: Any]] ?? []
                let dmg = assets.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg") }

                if Ver.isNewer(latest, than: self.currentVersion) {
                    self.pendingDigest = dmg?["digest"] as? String
                    self.phase = .available(version: latest,
                                            downloadURL: (dmg?["browser_download_url"] as? String) ?? page,
                                            pageURL: page,
                                            hasDMG: dmg != nil)
                } else {
                    self.pendingDigest = nil
                    self.phase = .upToDate(latest)
                }
            }
        }
    }

    private func maybeAutoInstall() {
        if case let .available(version, url, _, hasDMG) = phase, hasDMG {
            install(version: version, downloadURL: url, digest: pendingDigest)
        }
    }

    // MARK: - 安装

    /// 用户点「更新并重启」：下载 → 校验 → 挂载校验 → 暂存 → 交给脚本替换 → 退出
    /// - Parameter digest: release 里公布的 SHA256（可选）；有就核对下载文件的哈希
    func install(version: String, downloadURL: String, digest: String? = nil) {
        guard !isBusy else { return }
        phase = .downloading(version: version, progress: 0)

        Task { [weak self] in
            guard let self else { return }
            do {
                let dmg = try await Self.download(downloadURL) { ratio in
                    Task { @MainActor in
                        if case let .downloading(v, _) = self.phase {
                            self.phase = .downloading(version: v, progress: ratio)
                        }
                    }
                }
                self.phase = .installing(version: version)
                // 校验和 + 挂载 + 校验签名 + 暂存这串全是同步阻塞的 Process 调用，
                // 留在 @MainActor 上会让面板在挂载 DMG 那几秒冻住。
                // 整个丢到 detached 线程；@MainActor 这边只 await 结果、更新状态。
                try await Task.detached(priority: .utility) {
                    if let digest { try Self.verifyDigest(dmg, expected: digest) }
                    try Self.stageAndHandOff(dmg: dmg, expectedVersion: version)
                }.value
                // 脚本在等本进程退出，给它一点时间接手再退
                try? await Task.sleep(nanoseconds: 300_000_000)
                NSApp.terminate(nil)
            } catch {
                let message = (error as? UpdateError)?.message ?? error.localizedDescription
                self.phase = .failed(message)
                Self.reportFailure(message)
            }
        }
    }

    /// 校验包 → 拷到暂存区 → 写替换脚本 → 起脚本（脚本会先等我们退出）
    /// 非隔离：整段只碰静态工具和全局量，不读任何 @MainActor 状态，可在后台线程跑。
    nonisolated private static func stageAndHandOff(dmg: URL, expectedVersion: String) throws {
        let fm = FileManager.default
        let runningApp = URL(fileURLWithPath: Bundle.main.bundlePath)

        // Gatekeeper 的「随机路径」运行（AppTranslocation）替换不了，直接说清楚
        if runningApp.path.contains("AppTranslocation") {
            throw UpdateError(L("这个 App 是从 DMG 里直接运行的，没法自动替换。请先把它拖进「应用程序」再试。"))
        }
        // 目标目录不可写就别等到退出后才发现（那时候 App 已经没了）
        let targetDir = runningApp.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: targetDir.path) else {
            throw UpdateError(String(format: L("没有权限写入 %@。请把 App 拖进「应用程序」文件夹，或手动下载安装。"), targetDir.path))
        }

        let mount = fm.temporaryDirectory.appendingPathComponent("sentrymount-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? Self.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        try Self.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen",
                                          "-mountpoint", mount.path, dmg.path])
        let items = (try? fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? []
        guard let newApp = items.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError(L("下载的 DMG 里没有找到 App，可能下载到了错误的文件。"))
        }
        guard let bundle = Bundle(url: newApp),
              let downloadedID = bundle.bundleIdentifier,
              let currentID = Bundle.main.bundleIdentifier,
              downloadedID == currentID || Self.legacyBundleIDs.contains(downloadedID) else {
            throw UpdateError(L("下载的 App 不是 Sentry（bundle id 对不上），已中止。"))
        }
        let gotVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard Ver.compare(gotVersion, expectedVersion) != .orderedAscending else {
            throw UpdateError(String(format: L("下载到的是 %@，不是 %@，已中止。"), gotVersion, expectedVersion))
        }

        // 暂存（拷出来，DMG 就可以卸了）
        let stagingDir = SentrySupportDir.appendingPathComponent("Update", isDirectory: true)
        try? fm.removeItem(at: stagingDir)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let staging = stagingDir.appendingPathComponent("Sentry.app")
        try Self.run("/usr/bin/ditto", [newApp.path, staging.path])
        try Self.verifySignature(of: staging)
        try? fm.removeItem(at: dmg)

        // 替换脚本：等本进程退出 → 备份 → 放新包 → 重新打开；任何一步失败都回滚并重新打开旧的
        // 固定 ASCII 名：以前用本地化文案，中文/英文系统写出来的备份名不一样，
        // 断电后恢复要靠猜名字。现在脚本拿参数里的实际路径，恢复逻辑也认这个固定名。
        let backup = stagingDir.appendingPathComponent("Sentry-backup.app")
        let script = fm.temporaryDirectory.appendingPathComponent("sentry-update-\(UUID().uuidString.prefix(8)).sh")
        let logFile = stagingDir.appendingPathComponent("update.log")
        let body = """
        #!/bin/bash
        # Sentry 自动替换脚本（App 退出后执行）
        APP="$1"; NEW="$2"; BACKUP="$3"; PID="$4"; LOG="$5"
        /bin/printf '' > "$LOG" 2>/dev/null || LOG=/dev/null
        log() { /bin/printf '%s %s\\n' "$(/bin/date '+%H:%M:%S')" "$*" >> "$LOG" 2>/dev/null; }
        log "start APP=$APP PID=$PID"

        # 确认 Sentry 真的在跑：排除刚退出的旧 PID，避免把「旧进程还活着」当成启动成功
        running() {
          /usr/bin/pgrep -f "$APP/Contents/MacOS/Sentry" 2>/dev/null \\
            | /usr/bin/grep -v "^$PID$" | /usr/bin/grep -q .
        }

        # 重新打开并确认起来：刚换完 bundle 时 LaunchServices 缓存还指着旧包，
        # open 会静默失败；刷新注册 + open -n 强制新实例，重试到进程真的出现。
        relaunch() {
          local i=1
          while [ "$i" -le 6 ]; do
            log "open attempt $i"
            /usr/bin/open -n "$APP" >> "$LOG" 2>&1
            /bin/sleep 0.7
            if running; then log "launched on attempt $i"; return 0; fi
            for LS in \\
              "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" \\
              "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"; do
              if [ -x "$LS" ]; then "$LS" -f "$APP" >> "$LOG" 2>&1; break; fi
            done
            i=$((i+1))
          done
          log "FAILED to relaunch after 6 attempts"
          return 1
        }

        # 自愈：上次跑到「旧包已挪走、新包还没放好」时断电/强杀，本脚本没机会回滚。
        # 此时 APP 不存在而 BACKUP 在 —— 直接把旧包移回去，别让用户的 App 消失。
        if [ ! -e "$APP" ] && [ -e "$BACKUP" ]; then
          log "recover: main app missing, restoring backup"
          /bin/mv "$BACKUP" "$APP"
          relaunch
          exit 3
        fi

        # 等旧进程退出：先温柔等 30 秒，超时补一记 TERM，再给 5 秒，
        # 避免旧进程还活着就去替换 + open（那样 open 只会激活旧实例）。
        n=0
        while /bin/kill -0 "$PID" 2>/dev/null; do
          /bin/sleep 0.2
          n=$((n+1))
          if [ "$n" -gt 150 ]; then
            log "old process still alive after 30s, sending TERM"
            /bin/kill -TERM "$PID" 2>/dev/null
            m=0
            while /bin/kill -0 "$PID" 2>/dev/null && [ "$m" -lt 25 ]; do
              /bin/sleep 0.2; m=$((m+1))
            done
            break
          fi
        done
        log "old process gone, waited $((n / 5))s"
        /bin/sleep 0.6

        /bin/rm -rf "$BACKUP"
        if ! /bin/mv "$APP" "$BACKUP"; then
          log "FAIL: cannot move old app to backup"
          relaunch
          exit 1
        fi
        if /usr/bin/ditto "$NEW" "$APP"; then
          # 签名和哈希已在主进程校验过；这里只清掉从 DMG 带来的 quarantine 标记
          /usr/bin/xattr -dr com.apple.quarantine "$APP" 2>/dev/null
          log "new app installed"
          relaunch
          rc=$?
          /bin/rm -rf "$BACKUP" "$NEW"
          log "done rc=$rc"
          exit "$rc"
        else
          log "FAIL: ditto failed, rolling back"
          /bin/rm -rf "$APP"
          /bin/mv "$BACKUP" "$APP"
          relaunch
          exit 2
        fi
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, runningApp.path, staging.path, backup.path,
                             String(ProcessInfo.processInfo.processIdentifier), logFile.path]
        try process.run()
    }

    // MARK: - 校验

    /// 核对下载包的 SHA256（GitHub Release 的 asset digest）。
    /// 能挡下「下载被截断 / CDN 缓存坏了 / 半路被替换」。
    nonisolated private static func verifyDigest(_ file: URL, expected: String) throws {
        let hex = expected.lowercased().hasPrefix("sha256:") ? String(expected.dropFirst(7)) : expected
        // 用系统的 shasum：DMG 十几到几十兆，流式读一遍就够，不想为此多引一个框架
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", file.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError(L("算不出安装包的哈希，已中止。"))
        }
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let actual = text.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        guard actual == hex.lowercased() else {
            throw UpdateError(L("安装包校验和对不上（可能下载损坏或被替换），已中止。"))
        }
    }

    /// 签名自洽性校验。说清楚它能干什么、不能干什么：
    /// 能证明包是完整的、签名与内容一致；**证明不了发布者是谁**——本项目是 ad-hoc 签名，
    /// 没有 Team ID。要证明身份需要 Developer ID + 公证，或改用 Sparkle 的 EdDSA 签名。
    nonisolated private static func verifySignature(of app: URL) throws {
        do {
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        } catch {
            throw UpdateError(String(format: L("下载的 App 没通过签名校验，已中止。（%@）"), error.localizedDescription))
        }
    }

    // MARK: - 下载

    private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private var continuation: CheckedContinuation<URL, Error>?
        private var target: URL?
        private var onProgress: ((Double) -> Void)?
        private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

        func fetch(_ url: URL, onProgress: @escaping (Double) -> Void) async throws -> URL {
            self.onProgress = onProgress
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                session.downloadTask(with: url).resume()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            // 这个方法返回后临时文件就没了，必须当场搬走
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("Sentry-\(UUID().uuidString.prefix(8)).dmg")
            do {
                try FileManager.default.moveItem(at: location, to: dest)
                continuation?.resume(returning: dest)
            } catch {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error, continuation != nil else { return }
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }

    private static func download(_ urlString: String, onProgress: @escaping (Double) -> Void) async throws -> URL {
        guard let url = URL(string: urlString) else { throw UpdateError(L("下载地址不正确")) }
        let downloader = Downloader()
        let file = try await downloader.fetch(url, onProgress: onProgress)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size > 1024 * 100 else { throw UpdateError(L("下载下来的文件太小，可能不是安装包")) }
        return file
    }

    // MARK: - 小工具

    struct UpdateError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    nonisolated fileprivate static func run(_ tool: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw UpdateError(String(format: L("%@ 出错（%d）：%@"), URL(fileURLWithPath: tool).lastPathComponent, process.terminationStatus, text))
        }
    }

    /// 失败一律用系统警告框说清楚原因（这几步都可能被权限、磁盘、网络挡下）
    private static func reportFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("更新没有装成功")
        alert.informativeText = message
        alert.addButton(withTitle: L("好"))
        alert.runModal()
    }
}
