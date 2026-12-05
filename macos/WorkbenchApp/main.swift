import Cocoa
import WebKit

/// 视频剪辑 SOP 的 macOS 窗口。
/// 只负责打开现有工作台：不生成配置、不保存密钥、不代做人工关卡。
/// 自己启动的服务只绑定 127.0.0.1，窗口关闭时把它停掉。
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    private let bindHost = "127.0.0.1"
    private var root = ""
    private var python = ""
    private var report: [String: Any] = [:]
    private var webWindow: NSWindow?
    private var webView: WKWebView?
    private var overlay: NSTextField?
    private var setupWindow: NSWindow?
    private var setupText: NSTextView?
    private var continueButton: NSButton?
    private var allowQuitOnLastWindow = true
    private var quitting = false
    private var ownedPID: pid_t = 0
    private var ownedPort = 0
    private var pageReady = false
    private var serverProcess: Process?
    private var logHandle: FileHandle?
    private let logQueue = DispatchQueue(label: "video-clip-sop.workbench-log")

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        activate()
        guard let found = resolveRoot() else {
            tell("没有选择项目", "没有选择视频剪辑 SOP 的文件夹，应用将退出。")
            NSApp.terminate(nil)
            return
        }
        root = found
        saveRoot(found)
        guard let py = findPython() else {
            tell(
                "还不能打开工作台",
                "找不到 python3（需要 3.9 或更高）。请在终端运行 xcode-select --install，装好苹果命令行工具后再打开本应用。\n\n本应用不会生成配置，也不会保存密钥。"
            )
            NSApp.terminate(nil)
            return
        }
        python = py
        guard let checked = runCheck() else {
            tell("还不能打开工作台", "没能读到项目里的启动检查结果。请确认 3-工具/mac应用/launcher.py 还在。")
            NSApp.terminate(nil)
            return
        }
        report = checked
        cleanupStaleOwnedServer()
        let needsSetup = boolValue(report["needs_setup"], default: true)
        let canLaunch = boolValue(report["can_launch"], default: false)
        if needsSetup || !canLaunch {
            showSetup()
        } else {
            openWorkbench()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        allowQuitOnLastWindow
    }

    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        stopOwnedServer()
    }

    // MARK: 菜单

    private func buildMenus() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "视频剪辑 SOP")
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于视频剪辑 SOP", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "环境检查…", action: #selector(runEnvCheck(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "打开启动问卷", action: #selector(openQuestionnaire(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "在访达中显示项目", action: #selector(revealProject(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出视频剪辑 SOP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        editItem.submenu = edit
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let view = NSMenu(title: "显示")
        viewItem.submenu = view
        view.addItem(withTitle: "重新载入", action: #selector(reloadPage(_:)), keyEquivalent: "r")

        NSApp.mainMenu = main
    }

    @objc func showAbout(_ sender: Any?) {
        let credits = NSMutableAttributedString(string: """
        本地工作台窗口。只连接 127.0.0.1，不对外网开放。

        原作者：呆胶布
        https://daijiaobu.com/
        许可：MIT

        本应用只负责打开现有工作台，不改流程红线。
        挑选、看片、授权发布和改标准仍由你决定。发布只走定时，不会立即发布。
        """)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "视频剪辑 SOP",
            .applicationVersion: "1.0.0",
            .credits: credits,
        ])
    }

    @objc func revealProject(_ sender: Any?) {
        guard !root.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: root))
    }

    @objc func openQuestionnaire(_ sender: Any?) {
        let path = stringValue(report["questionnaire"])
            ?? (root as NSString).appendingPathComponent("启动问卷.md")
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else {
            tell("找不到启动问卷", "项目里没有 启动问卷.md。请确认选中的是仓库根目录。")
        }
    }

    @objc func reloadPage(_ sender: Any?) {
        guard let webView, let url = URL(string: pageURL), isLocalWorkbench(url) else { return }
        webView.load(URLRequest(url: url))
    }

    @objc func quitApp(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    // MARK: 项目位置

    private func resolveRoot() -> String? {
        if let env = ProcessInfo.processInfo.environment["VIDEO_CLIP_SOP_ROOT"], looksLikeRoot(env) {
            return env
        }
        if let walked = walkUp(from: Bundle.main.bundlePath) {
            return walked
        }
        if let res = Bundle.main.url(forResource: "project-root", withExtension: nil),
           let text = try? String(contentsOf: res, encoding: .utf8) {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if looksLikeRoot(path) { return path }
        }
        if let saved = savedRoot(), looksLikeRoot(saved) {
            return saved
        }
        while true {
            guard let picked = askForRoot() else { return nil }
            if looksLikeRoot(picked) { return picked }
            tell("这个文件夹不对", "请选择克隆下来的项目根目录。里面要有 AGENTS.md，以及 3-工具/工作台/server.py。")
        }
    }

    private func askForRoot() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择视频剪辑 SOP 文件夹"
        panel.message = "请选择已经克隆到这台 Mac 上的项目文件夹。里面应有 AGENTS.md 和「3-工具」。"
        panel.prompt = "选择这个文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    private func looksLikeRoot(_ path: String) -> Bool {
        let root = URL(fileURLWithPath: path)
        let fm = FileManager.default
        return fm.fileExists(atPath: root.appendingPathComponent("AGENTS.md").path)
            && fm.fileExists(atPath: root.appendingPathComponent("3-工具/工作台/server.py").path)
    }

    private func walkUp(from start: String) -> String? {
        var url = URL(fileURLWithPath: start)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            url.deleteLastPathComponent()
        }
        for _ in 0..<12 {
            if looksLikeRoot(url.path) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    private func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("视频剪辑SOP", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func savedRoot() -> String? {
        let url = supportDirectory().appendingPathComponent("project-path")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    private func saveRoot(_ path: String) {
        let url = supportDirectory().appendingPathComponent("project-path")
        try? (path + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func pidFileURL() -> URL {
        supportDirectory().appendingPathComponent("server.pid")
    }

    private func readPidFile() -> (pid: pid_t, port: Int)? {
        guard let text = try? String(contentsOf: pidFileURL(), encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2, let pid = pid_t(lines[0]), let port = Int(lines[1]), pid > 0 else { return nil }
        return (pid, port)
    }

    private func writePidFile(pid: pid_t, port: Int) {
        try? "\(pid)\n\(port)\n".write(to: pidFileURL(), atomically: true, encoding: .utf8)
    }

    private func clearPidFile() {
        try? FileManager.default.removeItem(at: pidFileURL())
    }

    // MARK: 检查

    private func runCheck() -> [String: Any]? {
        let script = (root as NSString).appendingPathComponent("3-工具/mac应用/launcher.py")
        let result = run(python, [script, "check", "--root", root, "--json"], cwd: root)
        guard result.code == 0 || result.code == 2, let json = jsonObject(result.stdout) else {
            return nil
        }
        return json
    }

    private func showSetup() {
        let title = stringValue(report["title"]) ?? "第一次打开前，先看这里"
        let message = stringValue(report["message"]) ?? ""
        let canLaunch = boolValue(report["can_launch"], default: false)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "视频剪辑 SOP"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 420)
        window.backgroundColor = NSColor(srgbRed: 0x0e / 255, green: 0x10 / 255, blue: 0x14 / 255, alpha: 1)

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 560))
        let heading = NSTextField(labelWithString: title)
        heading.frame = NSRect(x: 24, y: 512, width: 672, height: 28)
        heading.autoresizingMask = [.width, .minYMargin]
        heading.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        heading.textColor = .labelColor

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 68, width: 680, height: 430))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 680, height: 430))
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.font = NSFont.systemFont(ofSize: 14)
        text.textColor = .labelColor
        text.string = message
        text.textContainerInset = NSSize(width: 4, height: 8)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text

        let openQ = makeButton("打开启动问卷", #selector(openQuestionnaire(_:)), NSRect(x: 20, y: 18, width: 130, height: 32))
        let copy = makeButton("复制检查命令", #selector(copyHint(_:)), NSRect(x: 158, y: 18, width: 120, height: 32))
        let fix = makeButton("运行 check_env.py --fix", #selector(runFix(_:)), NSRect(x: 286, y: 18, width: 190, height: 32))
        let quit = makeButton("退出", #selector(quitApp(_:)), NSRect(x: 488, y: 18, width: 72, height: 32))
        let goTitle = canLaunch ? "仍要打开工作台" : "还不能打开"
        let go = makeButton(goTitle, #selector(continueToWorkbench(_:)), NSRect(x: 568, y: 18, width: 132, height: 32))
        go.keyEquivalent = "\r"
        go.isEnabled = canLaunch
        for button in [openQ, copy, fix, quit, go] {
            button.autoresizingMask = [.maxYMargin]
            content.addSubview(button)
        }
        quit.autoresizingMask = [.minXMargin, .maxYMargin]
        go.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(heading)
        content.addSubview(scroll)
        window.contentView = content
        window.center()
        setupWindow = window
        setupText = text
        continueButton = go
        window.makeKeyAndOrderFront(nil)
        activate()
    }

    @objc func copyHint(_ sender: Any?) {
        let hint = stringValue(report["shell_hint"]) ?? "python3 3-工具/check_env.py --fix"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hint, forType: .string)
    }

    @objc func continueToWorkbench(_ sender: Any?) {
        guard boolValue(report["can_launch"], default: false) else { return }
        continueButton?.isEnabled = false
        openWorkbench()
    }

    @objc func runFix(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "运行环境检查？"
        alert.informativeText = "将运行项目里的 python3 3-工具/check_env.py --fix。\n它只会建立还缺的文件夹和空数据库，不会生成 配置.json，也不会写入密钥。"
        alert.addButton(withTitle: "运行")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runCheckEnv(fix: true)
    }

    @objc func runEnvCheck(_ sender: Any?) {
        guard !root.isEmpty else { return }
        runCheckEnv(fix: false)
    }

    private func runCheckEnv(fix: Bool) {
        let script = (root as NSString).appendingPathComponent("3-工具/check_env.py")
        var args = [script]
        if fix { args.append("--fix") }
        let title = fix ? "check_env.py --fix" : "环境检查"
        showTextWindow(title: "正在检查环境…", text: "正在运行 \(title)，请稍等。标成「用户」的项需要你自己安装或登录，应用不会代填账号。")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.run(self.python, args, cwd: self.root)
            let output = self.decode(result.stdout) + self.decode(result.stderr)
            DispatchQueue.main.async {
                var refreshed = ""
                if fix, let checked = self.runCheck() {
                    self.report = checked
                    let canLaunch = self.boolValue(checked["can_launch"], default: false)
                    self.setupText?.string = (self.stringValue(checked["message"]) ?? "") + "\n\n—— 检查输出 ——\n" + output
                    self.continueButton?.isEnabled = canLaunch
                    self.continueButton?.title = canLaunch ? "仍要打开工作台" : "还不能打开"
                    refreshed = "\n\n做完后可以回到上一个窗口。数据库准备好就可以打开工作台；配置仍要按启动问卷来，应用不会替你写。"
                }
                self.showTextWindow(title: title, text: output + refreshed)
            }
        }
    }

    // MARK: 工作台窗口

    private var pagePort: Int {
        intValue(report["port"]) ?? 8765
    }

    private var pageURL: String {
        if let url = stringValue(report["url"]), url.hasPrefix("http://127.0.0.1:") {
            return url
        }
        return "http://127.0.0.1:\(pagePort)/"
    }

    private func openWorkbench() {
        if webWindow == nil {
            makeWebWindow()
        }
        allowQuitOnLastWindow = false
        webWindow?.makeKeyAndOrderFront(nil)
        setupWindow?.orderOut(nil)
        allowQuitOnLastWindow = true
        activate()
        setOverlay("正在打开工作台…\n只连接 127.0.0.1")
        DispatchQueue.global(qos: .userInitiated).async {
            self.launchServerIfNeeded()
        }
    }

    private func makeWebWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "视频剪辑 SOP 工作台"
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 960, height: 640)
        window.isRestorable = false
        window.backgroundColor = NSColor(srgbRed: 0x0e / 255, green: 0x10 / 255, blue: 0x14 / 255, alpha: 1)
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: window.contentView?.bounds ?? .zero, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.allowsMagnification = true
        web.underPageBackgroundColor = window.backgroundColor
        window.contentView = web
        window.center()
        webWindow = window
        webView = web
    }

    private func setOverlay(_ text: String) {
        DispatchQueue.main.async {
            self.overlay?.removeFromSuperview()
            guard let web = self.webView else { return }
            let label = NSTextField(wrappingLabelWithString: text)
            label.frame = web.bounds.insetBy(dx: 40, dy: 40)
            label.autoresizingMask = [.width, .height]
            label.alignment = .center
            label.font = NSFont.systemFont(ofSize: 16)
            label.textColor = NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1)
            web.addSubview(label)
            self.overlay = label
        }
    }

    private func clearOverlay() {
        DispatchQueue.main.async {
            self.overlay?.removeFromSuperview()
            self.overlay = nil
        }
    }

    private func launchServerIfNeeded() {
        let port = pagePort
        if let saved = readPidFile(), saved.port != port, confirmOwns(pid: saved.pid, port: saved.port) {
            signalStop(pid: saved.pid, port: saved.port)
            clearPidFile()
        }
        if probe() {
            if let saved = readPidFile(), saved.port == port, confirmOwns(pid: saved.pid, port: port) {
                ownedPID = saved.pid
                ownedPort = port
                DispatchQueue.main.async { self.webWindow?.title = "视频剪辑 SOP 工作台" }
            } else {
                ownedPID = 0
                if let saved = readPidFile(), saved.port == port {
                    clearPidFile()
                }
                DispatchQueue.main.async { self.webWindow?.title = "视频剪辑 SOP 工作台（沿用已打开的服务）" }
            }
            loadPage()
            return
        }
        if let saved = readPidFile(), saved.port == port, confirmOwns(pid: saved.pid, port: port) {
            signalStop(pid: saved.pid, port: port)
            clearPidFile()
        }
        if portBusy(port) {
            DispatchQueue.main.async {
                self.setOverlay("这个端口已经被别的程序占用。\n请关掉那个程序，或在 配置.json 里改「工作台端口」。本应用不会改去监听 0.0.0.0。")
                self.tell("端口被占用", "127.0.0.1:\(port) 上已有别的程序。工作台没有启动。")
            }
            return
        }
        DispatchQueue.main.async {
            self.startServer()
        }
    }

    private func startServer() {
        guard let command = stringArray(report["command"]), commandIsLocal(command) else {
            DispatchQueue.main.async {
                self.tell("拒绝启动", "启动命令不是只绑定 127.0.0.1，已停止。")
            }
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: command[0])
        proc.arguments = Array(command.dropFirst())
        proc.currentDirectoryURL = URL(fileURLWithPath: root)
        proc.environment = augmentedEnvironment()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        openLog()
        attachLog(outPipe)
        attachLog(errPipe)
        do {
            try proc.run()
        } catch {
            DispatchQueue.main.async {
                self.setOverlay("工作台没有启动。\n\(error.localizedDescription)")
                self.tell("没有启动", "无法运行工作台：\(error.localizedDescription)")
            }
            return
        }
        ownedPID = proc.processIdentifier
        ownedPort = pagePort
        serverProcess = proc
        writePidFile(pid: ownedPID, port: ownedPort)
        proc.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                self?.serverExited(process)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            self.waitUntilUp(attempts: 30)
        }
    }

    private func waitUntilUp(attempts: Int) {
        if probe() {
            loadPage()
            return
        }
        if attempts <= 0 || (ownedPID > 0 && !processAlive(ownedPID)) {
            let detail = recentLog()
            DispatchQueue.main.async {
                let extra = detail.isEmpty ? "" : "\n\n" + detail
                self.setOverlay("工作台没有起来。若还没有数据库或配置，请先看启动问卷，并运行 python3 3-工具/check_env.py --fix。\(extra)")
                self.tell("工作台没有起来", "请先按「启动问卷.md」准备 配置.json，再在项目根目录运行 python3 3-工具/check_env.py --fix。应用没有改配置，也没有写密钥。\(extra)")
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
            self.waitUntilUp(attempts: attempts - 1)
        }
    }

    private func loadPage() {
        DispatchQueue.main.async {
            guard let url = URL(string: self.pageURL), self.isLocalWorkbench(url) else { return }
            self.pageReady = true
            self.clearOverlay()
            self.webView?.load(URLRequest(url: url))
        }
    }

    private func serverExited(_ process: Process) {
        guard !quitting else { return }
        guard process.processIdentifier == ownedPID else { return }
        ownedPID = 0
        clearPidFile()
        guard pageReady else { return }
        let detail = recentLog()
        setOverlay("工作台进程已停止。\n" + detail)
        tell("工作台已停止", "本应用启动的服务退出了。可以关掉窗口后重新打开。\n" + detail)
    }

    private func stopOwnedServer() {
        let pid = ownedPID
        let port = ownedPort
        ownedPID = 0
        guard pid > 0 else { return }
        signalStop(pid: pid, port: port)
        clearPidFile()
        serverProcess = nil
    }

    private func signalStop(pid: pid_t, port: Int) {
        guard confirmOwns(pid: pid, port: port) else { return }
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if kill(pid, 0) != 0 { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if kill(pid, 0) == 0 && confirmOwns(pid: pid, port: port) {
            kill(pid, SIGKILL)
        }
    }

    private func cleanupStaleOwnedServer() {
        guard let saved = readPidFile() else { return }
        if saved.port != pagePort && confirmOwns(pid: saved.pid, port: saved.port) {
            signalStop(pid: saved.pid, port: saved.port)
            clearPidFile()
        }
    }

    private func confirmOwns(pid: pid_t, port: Int) -> Bool {
        let script = (root as NSString).appendingPathComponent("3-工具/mac应用/launcher.py")
        let result = run(python, [script, "owns", "--pid", String(pid), "--port", String(port)], cwd: root)
        return result.code == 0
    }

    private func portBusy(_ port: Int) -> Bool {
        let script = (root as NSString).appendingPathComponent("3-工具/mac应用/launcher.py")
        let result = run(python, [script, "listen", "--port", String(port), "--json"], cwd: root)
        guard let json = jsonObject(result.stdout) else { return false }
        return boolValue(json["busy"], default: false)
    }

    private func processAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    private func probe() -> Bool {
        guard let url = URL(string: pageURL), isLocalWorkbench(url) else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.4
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { sem.signal() }
            guard let http = response as? HTTPURLResponse else { return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let server = http.value(forHTTPHeaderField: "Server") ?? ""
            if http.statusCode == 200 && text.contains("视频剪辑 SOP") {
                ok = true
            } else if http.statusCode == 401 && (text.contains("需要密码") || server.contains("SOP")) {
                ok = true
            }
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 0.8)
        return ok
    }

    private func commandIsLocal(_ command: [String]) -> Bool {
        guard let index = command.firstIndex(of: "--bind"), index + 1 < command.count else { return false }
        if command[index + 1] != bindHost { return false }
        if command.contains("0.0.0.0") || command.contains("::") { return false }
        return command.contains("--no-open") && command.count >= 2
    }

    // MARK: 网页只留在本机

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if isLocalWorkbench(url) {
            decisionHandler(.allow)
            return
        }
        if url.scheme == "about" || url.scheme == "data" {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated,
           let scheme = url.scheme, scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if isLocalWorkbench(url) {
                webView.load(URLRequest(url: url))
            } else if let scheme = url.scheme, scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        setOverlay("页面没有打开。\n工作台只应从 127.0.0.1 打开。\n\(ns.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let host = challenge.protectionSpace.host.lowercased()
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
              host == "127.0.0.1" || host == "localhost" else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if challenge.previousFailureCount >= 3 {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "工作台需要密码"
            alert.informativeText = "用户名可以随便填。密码是你以前为工作台设置的那个（钥匙串或环境变量）。本窗口不会把密码写进项目或仓库。"
            let user = NSTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
            user.placeholderString = "用户名（随意）"
            let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            pass.placeholderString = "密码"
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 60))
            box.addSubview(user)
            box.addSubview(pass)
            alert.accessoryView = box
            alert.addButton(withTitle: "进入")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                let name = user.stringValue.isEmpty ? "sop" : user.stringValue
                let cred = URLCredential(user: name, password: pass.stringValue, persistence: .forSession)
                completionHandler(.useCredential, cred)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    private func isLocalWorkbench(_ url: URL) -> Bool {
        guard url.scheme == "http" else { return false }
        let host = (url.host ?? "").lowercased()
        return host == "127.0.0.1" || host == "localhost"
    }

    // MARK: 进程与日志

    private struct ProcResult {
        var code: Int32
        var stdout: Data
        var stderr: Data
    }

    private func run(_ executable: String, _ args: [String], cwd: String?) -> ProcResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        proc.environment = augmentedEnvironment()
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        do {
            try proc.run()
        } catch {
            return ProcResult(code: 127, stdout: Data(), stderr: Data(String(describing: error).utf8))
        }
        let group = DispatchGroup()
        var stdout = Data()
        var stderr = Data()
        group.enter()
        DispatchQueue.global().async {
            stdout = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            stderr = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()
        return ProcResult(code: proc.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private func augmentedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let prefix = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let path = env["PATH"], !path.isEmpty {
            env["PATH"] = prefix + ":" + path
        } else {
            env["PATH"] = prefix
        }
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    private func findPython() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            (home as NSString).appendingPathComponent(".local/bin/python3"),
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            candidates.append((dir as NSString).appendingPathComponent("python3"))
        }
        candidates.append("/usr/bin/python3")
        for cand in candidates {
            if pythonWorks(cand) { return cand }
        }
        return nil
    }

    private func pythonWorks(_ path: String) -> Bool {
        // 没装命令行工具时，/usr/bin/python3 可能是会卡住的安装桩。限时，避免双击后没反应。
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["-c", "import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(8)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return false
        }
        return proc.terminationStatus == 0
    }

    private func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func stringValue(_ any: Any?) -> String? {
        if let text = any as? String { return text.isEmpty ? nil : text }
        return nil
    }

    private func stringArray(_ any: Any?) -> [String]? {
        if let items = any as? [String] { return items }
        if let items = any as? [Any] { return items.compactMap { $0 as? String } }
        return nil
    }

    private func intValue(_ any: Any?) -> Int? {
        if let number = any as? Int { return number }
        if let number = any as? NSNumber { return number.intValue }
        return nil
    }

    private func boolValue(_ any: Any?, default def: Bool) -> Bool {
        if let flag = any as? Bool { return flag }
        if let number = any as? NSNumber { return number.boolValue }
        return def
    }

    private func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? ""
    }

    private func logDirectory() -> URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Logs/视频剪辑SOP", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func openLog() {
        let url = logDirectory().appendingPathComponent("workbench.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber), size.intValue > 400_000 {
            try? Data().write(to: url)
        }
        logHandle = try? FileHandle(forWritingTo: url)
        logHandle?.seekToEndOfFile()
        appendLog("\n---- 启动 \(ISO8601DateFormatter().string(from: Date())) ----\n")
    }

    private func attachLog(_ pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.appendLogData(data)
        }
    }

    private func appendLogData(_ data: Data) {
        logQueue.async {
            try? self.logHandle?.write(contentsOf: data)
        }
    }

    private func appendLog(_ text: String) {
        appendLogData(Data(text.utf8))
    }

    private func recentLog() -> String {
        let url = logDirectory().appendingPathComponent("workbench.log")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return "日志：\(url.path)"
        }
        let text = String(data: data.suffix(1200), encoding: .utf8) ?? ""
        return "日志：\(url.path)\n\(text)"
    }

    private func showTextWindow(title: String, text: String) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: window.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.string = text
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        window.contentView = scroll
        window.center()
        window.makeKeyAndOrderFront(nil)
        textWindows.append(window)
    }

    private var textWindows: [NSWindow] = []

    private func makeButton(_ title: String, _ action: Selector, _ frame: NSRect) -> NSButton {
        let button = NSButton(frame: frame)
        button.title = title
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.target = self
        button.action = action
        return button
    }

    private func tell(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
