import AppKit
import Darwin

let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.niuma.encourager"
let lockPath = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(bundleIdentifier).instance.lock").path
// 进程退出时系统释放锁，更新助手启动时也不会继承锁描述符。
let instanceLock = open(lockPath, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
if instanceLock >= 0 && flock(instanceLock, LOCK_EX | LOCK_NB) != 0 {
    let lockError = errno
    close(instanceLock)
    if lockError == EWOULDBLOCK { exit(EXIT_SUCCESS) }
}

let app = NSApplication.shared
// 兼容没有使用实例锁的旧版。
if NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).contains(where: {
    $0.processIdentifier != getpid() && $0.isFinishedLaunching && !$0.isTerminated
}) {
    exit(EXIT_SUCCESS)
}
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
