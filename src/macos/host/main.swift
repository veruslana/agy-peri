import AppKit
import Darwin
import Foundation

final class PeriAppDelegate: NSObject, NSApplicationDelegate {
    private let pluginRoot: String
    private let showNow: Bool
    private let debugMode: Bool
    private var controller: PeriOverlayController?

    init(pluginRoot: String, showNow: Bool, debugMode: Bool) {
        self.pluginRoot = pluginRoot
        self.showNow = showNow
        self.debugMode = debugMode
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = PeriOverlayController(
            pluginRoot: pluginRoot,
            showImmediately: showNow,
            debugMode: debugMode
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdownPeri()
    }
}

private func acquireSingleInstanceLock() -> Int32 {
    let lockPath = PeriConstants.lockFilePath()
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { return -1 }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        return -1
    }
    // Keep fd open for the lifetime of the process so kernel releases lock automatically on exit
    let pidStr = "\(getpid())\n"
    ftruncate(fd, 0)
    _ = pidStr.withCString { write(fd, $0, strlen($0)) }
    return fd
}

private func resolvePluginRoot() -> String {
    let execUrl = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let exeDir = execUrl.deletingLastPathComponent()
    let parentDir = exeDir.deletingLastPathComponent()
    let fm = FileManager.default
    if fm.fileExists(atPath: parentDir.appendingPathComponent("ui").path) {
        return parentDir.path
    }
    return exeDir.path
}

private func runHostMain() {
    var showNow = false
    var debugMode = false
    for arg in CommandLine.arguments.dropFirst() {
        if arg.caseInsensitiveCompare("--show") == .orderedSame ||
            arg.caseInsensitiveCompare("--demo") == .orderedSame {
            showNow = true
        } else if arg.caseInsensitiveCompare("--debug") == .orderedSame {
            debugMode = true
        }
    }

    let lockFd = acquireSingleInstanceLock()
    if lockFd < 0 {
        // Already running — ask existing instance to surface immediately
        _ = PeriIpcServers.sendControlCommand("{\"_cmd\":\"show\"}")
        exit(0)
    }

    // Ignore SIGPIPE globally so closed client sockets never kill the daemon
    signal(SIGPIPE, SIG_IGN)

    let pluginRoot = resolvePluginRoot()

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory) // Pure menu-bar + floating overlay (zero Dock icon)
    let delegate = PeriAppDelegate(pluginRoot: pluginRoot, showNow: showNow, debugMode: debugMode)
    app.delegate = delegate

    // Handle SIGTERM / SIGINT cleanly so socket & lock files are tidied up
    let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    signal(SIGTERM, SIG_IGN)
    sigTermSrc.setEventHandler {
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        exit(0)
    }
    sigTermSrc.resume()

    let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    signal(SIGINT, SIG_IGN)
    sigIntSrc.setEventHandler {
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        exit(0)
    }
    sigIntSrc.resume()

    app.run()
    _ = lockFd
}

runHostMain()
