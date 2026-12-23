import Foundation

/// 单个检测任务的硬超时。
///
/// 为什么需要它：一轮扫描是「所有任务都回来才算结束」，而网络卡死（尤其挂着本地代理 /
/// 隧道时）会出现一种状态——连接建立了，数据一直不来。这种状态不一定会触发 URLSession
/// 的 15 秒超时，请求能挂好几分钟。几十个 App 里只要有一个这样挂着，进度条就永远停在
/// 最后一格，用户看到的就是「卡在 95% 几分钟」。
///
/// 为什么不用 withTaskGroup 做赛跑：结构化并发的 TaskGroup 在函数返回前必须等**所有**
/// 子任务结束；超时那一支如果自己不退出（卡住的请求正是如此），组就永远退不出来，等于
/// 没加超时。所以这里用非结构化的 Task.detached 跟定时器赛跑：谁先到谁交结果，另一支
/// 回来时 continuation 已经被取走，结果直接丢弃——它自己在后台跑完，不再拖累任何人。
enum TaskDeadline {
    /// 单个 App 的硬上限：单次请求 15 秒 + GitHub 镜像兜底再 15 秒，留 10 秒余量。
    /// 真挂住的就放弃这一条（15 分钟后会自动重试），不拖住整轮。
    static let checkSeconds: TimeInterval = 40

    /// 跑 `work`，最多等 `seconds`；超时就用 `onTimeout()` 的结果收场。
    static func race<T: Sendable>(seconds: TimeInterval,
                                  onTimeout: @escaping @Sendable () -> T,
                                  _ work: @escaping @Sendable () async -> T) async -> T {
        await withCheckedContinuation { (cont: CheckedContinuation<T, Never>) in
            let gate = Gate(cont: cont, onTimeout: onTimeout)
            Task.detached(priority: .utility) { await gate.finish(work()) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                gate.expire()
            }
        }
    }

    /// 保证 continuation 只被 resume 一次：两条路（work 完成 / 定时器到期）谁先到算谁。
    /// 后到的那个连兜底结果都不构造，绝不能再 resume —— 重复 resume 是运行时崩溃。
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<T, Never>?
        private let onTimeout: @Sendable () -> T

        init(cont: CheckedContinuation<T, Never>, onTimeout: @escaping @Sendable () -> T) {
            self.cont = cont
            self.onTimeout = onTimeout
        }

        func finish(_ value: T) { resume(value) }

        /// 定时器到期时，先看 continuation 还在不在——只有任务真没回来才构造兜底结果。
        /// 以前无条件先算 onTimeout()：任务早完成时也白构造一次，一轮 123 个 App 就是
        /// 123 次无用构造；更要命的是以后给 onTimeout 加任何副作用都会被凭空触发。
        /// 注意 onTimeout 在锁外调用：拿到 continuation、解锁之后再算，不阻塞另一条路。
        func expire() {
            lock.lock()
            let c = cont
            cont = nil
            lock.unlock()
            guard let c else { return }
            c.resume(returning: onTimeout())
        }

        private func resume(_ value: T) {
            lock.lock()
            let c = cont
            cont = nil
            lock.unlock()
            c?.resume(returning: value)
        }
    }
}

/// 用户扫描看门狗的复位判定。
///
/// `userScanning` 是「扫描中」动画的唯一信号，任何出口漏了复位都会让界面永久停在扫描中、
/// 且按钮被 `guard !checking` 锁死。两条复位条件：
///  · 孤儿态：动画亮着，但底层既没在扫盘、也没在检测、也没排队补跑 —— 正常流程里
///    rescan 完成到 checkAll 置 checking=true 是同步衔接的，不会出现这个空档，
///    所以只要出现就一定是状态漏复位；
///  · 绝对上限：底层任务真挂死时连 checking 都下不来，到点强制收场让用户能重新点。
enum ScanWatchdog {
    static func shouldReset(userScanning: Bool, scanning: Bool, checking: Bool,
                            pendingUserScan: Bool, elapsed: TimeInterval,
                            hardLimit: TimeInterval = 5 * 60) -> Bool {
        guard userScanning else { return false }
        let orphaned = !scanning && !checking && !pendingUserScan
        return orphaned || elapsed >= hardLimit
    }
}
