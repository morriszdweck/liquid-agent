// Liquid Agent for macOS: a window onto the Liquid Agent that runs on this computer. It starts that
// copy (installing it the first time, with the same installer as the one-line
// command) and shows it with WebKit, the engine Safari uses, so the app is a few
// megabytes instead of a copy of Chromium. The agent updates itself, so this
// shell rarely needs a new version.
//
// Build it with build.sh.

import AppKit
import CoreGraphics
import UserNotifications
import WebKit

// MARK: - This app

enum Product {
  static let name = "Liquid Agent"
  /// What /healthz answers with.
  static let id = "liquid-agent"
  static let portVariable = "LIQUID_AGENT_PORT"
  static let defaultPort = 8170
  static let root = home(".liquid-agent")
  static let data = home("Library/Application Support/LiquidAgent")
  static let command = "liquid-agent"
  static let installer = "https://raw.githubusercontent.com/morriszdweck/liquid-agent/main/install.sh"
  static let installerEnvironment = ["LIQUID_AGENT_NO_OPEN": "1", "LIQUID_AGENT_DESKTOP": "1"]
  static let website = URL(string: "https://liquid-agent.mincoffical.codes")!
  /// The microphone and camera, for voice chat and dictation.
  static let media: Set<String> = ["microphone", "camera"]
  /// Added to the user agent. The page also gets the "desktop" class from this app.
  static let userAgentToken = "LiquidAgentDesktop/2"
}

func home(_ path: String) -> URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(path) }

let port = Int(ProcessInfo.processInfo.environment[Product.portVariable] ?? "") ?? Product.defaultPort
let origin = "http://127.0.0.1:\(port)"
let serverScript = Product.root.appendingPathComponent("app/server/index.js")
let serverLog = Product.data.appendingPathComponent("logs/server.log")

func isLocal(_ url: URL?) -> Bool {
  guard let url, url.scheme == "http", url.host == "127.0.0.1" else { return false }
  return url.port == port
}

struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

// MARK: - What the app asks of macOS (the self-test swaps these out)

struct System {
  var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
  var openLog: () -> Void = { NSWorkspace.shared.open(serverLog) }
  var ask: (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void = { alert, window, done in
    alert.beginSheetModal(for: window, completionHandler: done)
  }
  var chooseFiles: (NSOpenPanel, NSWindow, @escaping ([URL]?) -> Void) -> Void = { panel, window, done in
    panel.beginSheetModal(for: window) { done($0 == .OK ? panel.urls : nil) }
  }
  var chooseDestination: (NSSavePanel, NSWindow, @escaping (URL?) -> Void) -> Void = { panel, window, done in
    panel.beginSheetModal(for: window) { done($0 == .OK ? panel.url : nil) }
  }
  var install: (@escaping (String) -> Void) async throws -> Void = runInstaller
  var launchServer: () throws -> Void = startServer
  var captureScreen: (@escaping (String?, String?) -> Void) -> Void = captureMainScreen
  var notifier: Notifier = SystemNotifier()
}

var system = System()

// MARK: - The copy of Liquid Agent on this computer

let quickSession: URLSession = {
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForRequest = 1.5
  return URLSession(configuration: config)
}()

func running() async -> Bool {
  guard let (data, _) = try? await quickSession.data(from: URL(string: "\(origin)/healthz")!),
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { return false }
  return body["app"] as? String == Product.id
}

func waitUntilRunning(seconds: Int) async -> Bool {
  for _ in 0..<(seconds * 2) {
    if await running() { return true }
    try? await Task.sleep(nanoseconds: 500_000_000)
  }
  return false
}

/// The Node.js the installer picked: it is written into the command it makes.
func installedNode() -> String? {
  let fm = FileManager.default
  if let script = try? String(contentsOf: Product.root.appendingPathComponent("bin/\(Product.command)"), encoding: .utf8),
     let match = script.range(of: #"nohup "[^"]+" "\$ROOT/app/server/index\.js""#, options: .regularExpression) {
    let node = script[match].dropFirst(7).prefix { $0 != "\"" }
    if fm.fileExists(atPath: String(node)) { return String(node) }
  }
  let fallbacks = [Product.root.appendingPathComponent("node/bin/node").path, "/opt/homebrew/bin/node", "/usr/local/bin/node"]
  return fallbacks.first { fm.fileExists(atPath: $0) }
}

var startedServer = false

/// Starts the server in its own session, like the command does, so it keeps running
/// reminders and routines on its own schedule.
func startServer() throws {
  guard let node = installedNode() else {
    throw Failure("Couldn't find Node.js for \(Product.name). Reinstall it from \(Product.website.host!).")
  }
  try FileManager.default.createDirectory(at: serverLog.deletingLastPathComponent(), withIntermediateDirectories: true)
  var attributes: posix_spawnattr_t?
  posix_spawnattr_init(&attributes)
  defer { posix_spawnattr_destroy(&attributes) }
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
  var files: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&files)
  defer { posix_spawn_file_actions_destroy(&files) }
  posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&files, 1, serverLog.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
  posix_spawn_file_actions_adddup2(&files, 1, 2)
  var environment = ProcessInfo.processInfo.environment
  environment[Product.portVariable] = String(port)
  let arguments: [String] = [node, serverScript.path]
  let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
  let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
  defer { (argv + envp).forEach { free($0) } }
  var pid: pid_t = 0
  let status = posix_spawn(&pid, node, &files, &attributes, argv, envp)
  guard status == 0 else { throw Failure("Couldn't start \(Product.name): \(String(cString: strerror(status))).") }
  startedServer = true
  // Collect it when it exits, so it doesn't linger as a zombie.
  DispatchQueue.global().async { waitpid(pid, nil, 0) }
}

/// Quitting stops the copy this app started; one started from the command line keeps running.
/// By path, not by process id: an update hands over to a new process.
func stopServerIfStarted() {
  guard startedServer else { return }
  let pkill = Process()
  pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
  pkill.arguments = ["-f", serverScript.path]
  try? pkill.run()
}

/// The last 2,000 characters the installer printed, for the error if it stops.
final class Tail: @unchecked Sendable {
  private var text = ""
  private let lock = NSLock()
  func add(_ s: String) { lock.lock(); text = String((text + s).suffix(2000)); lock.unlock() }
  var lastLine: String? {
    lock.lock(); defer { lock.unlock() }
    return text.split(separator: "\n").map(clean).last { !$0.isEmpty }
  }
}

func clean<S: StringProtocol>(_ line: S) -> String {
  String(line)
    .replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)
    .replacingOccurrences(of: "^→\\s*", with: "", options: .regularExpression)
    .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Runs the one-line installer, showing what it prints on the setup screen.
func runInstaller(say: @escaping (String) -> Void) async throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/bin/bash")
  process.arguments = ["-c", "curl -fsSL \(Product.installer) | bash"]
  var environment = ProcessInfo.processInfo.environment
  for (key, value) in Product.installerEnvironment { environment[key] = value }
  environment[Product.portVariable] = String(port)
  process.environment = environment
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  let tail = Tail()
  output.fileHandleForReading.readabilityHandler = { handle in
    let chunk = String(decoding: handle.availableData, as: UTF8.self)
    guard !chunk.isEmpty else { return }
    tail.add(chunk)
    for line in chunk.split(separator: "\n") {
      let text = clean(line)
      if !text.isEmpty { DispatchQueue.main.async { say(text) } }
    }
  }
  try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
    process.terminationHandler = { process in
      output.fileHandleForReading.readabilityHandler = nil
      if process.terminationStatus == 0 { done.resume() } else { done.resume(throwing: Failure(tail.lastLine ?? "The installer stopped.")) }
    }
    do { try process.run() } catch { done.resume(throwing: error) }
  }
}

// MARK: - Looking at the screen

/// "Look at my screen": a picture of the whole main screen, as a data URL. WebKit in an
/// app can't share the screen by itself, so the page's getDisplayMedia comes here.
func captureMainScreen(_ done: @escaping (String?, String?) -> Void) {
  // Without the permission a capture shows only the desktop picture, so ask first.
  guard CGPreflightScreenCaptureAccess() else {
    CGRequestScreenCaptureAccess()
    return done(nil, "Allow \(Product.name) under Screen Recording in System Settings › Privacy & Security, then try again.")
  }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent("screen-\(UUID().uuidString).jpg")
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  process.arguments = ["-x", "-m", "-t", "jpg", file.path]
  process.terminationHandler = { _ in
    let data = try? Data(contentsOf: file)
    try? FileManager.default.removeItem(at: file)
    DispatchQueue.main.async {
      if let data, !data.isEmpty { done("data:image/jpeg;base64," + data.base64EncodedString(), nil) } else { done(nil, "Couldn't capture the screen.") }
    }
  }
  do { try process.run() } catch { done(nil, error.localizedDescription) }
}

// MARK: - Notifications

/// The page's Notification, delivered as Mac notifications: WebKit in an app has none of its own.
protocol Notifier: AnyObject {
  /// "granted", "denied" or "default", as the page's Notification.permission says it.
  func permission(_ done: @escaping (String) -> Void)
  func request(_ done: @escaping (String) -> Void)
  func show(id: String, title: String, body: String, tag: String)
  func close(id: String)
  var clicked: ((String) -> Void)? { get set }
}

final class SystemNotifier: NSObject, Notifier, UNUserNotificationCenterDelegate {
  var clicked: ((String) -> Void)?
  private var center: UNUserNotificationCenter { .current() }

  override init() {
    super.init()
    center.delegate = self
  }

  private static func name(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional: return "granted"
    case .denied: return "denied"
    default: return "default"
    }
  }

  func permission(_ done: @escaping (String) -> Void) {
    center.getNotificationSettings { settings in DispatchQueue.main.async { done(Self.name(settings.authorizationStatus)) } }
  }

  func request(_ done: @escaping (String) -> Void) {
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in self.permission(done) }
  }

  func show(id: String, title: String, body: String, tag: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.userInfo = ["id": id]
    // Like the web: a new notification with the same tag replaces the old one.
    center.add(UNNotificationRequest(identifier: tag.isEmpty ? id : "tag:\(tag)", content: content, trigger: nil))
  }

  func close(id: String) {
    center.getDeliveredNotifications { delivered in
      let ids = delivered.filter { $0.request.content.userInfo["id"] as? String == id }.map(\.request.identifier)
      self.center.removeDeliveredNotifications(withIdentifiers: ids)
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.banner, .list, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler done: @escaping () -> Void) {
    let id = response.notification.request.content.userInfo["id"] as? String ?? ""
    DispatchQueue.main.async { self.clicked?(id) }
    done()
  }
}

// MARK: - Scripts the app adds to its pages

/// Marks the page as the Mac app, styles the title bar and gives the page Mac notifications.
/// The page has the same styles for the "desktop" class; these are here too so they
/// don't wait for the agent to update. The top bars move the window, and the traffic
/// lights take the place of the logo and name.
func pageScript(permission: String) -> String {
  #"""
  (() => {
    if (location.origin !== \#(json(origin))) return;
    document.documentElement.classList.add("desktop");
    const style = document.createElement("style");
    style.textContent = `
      .sidebar-head { justify-content: flex-end; }
      .sidebar-head .brand { display: none; }
      @media (max-width: 820px) { .topbar { padding-left: 80px; } }
    `;
    document.documentElement.appendChild(style);

    const post = (message) => window.webkit.messageHandlers.notify.postMessage(message);
    let permission = \#(json(permission));
    const live = new Map();
    let next = 0;
    class Notification extends EventTarget {
      constructor(title, options = {}) {
        super();
        this.title = String(title);
        this.body = options.body == null ? "" : String(options.body);
        this.tag = options.tag == null ? "" : String(options.tag);
        this.icon = options.icon ?? "";
        this.data = options.data ?? null;
        this.onclick = this.onclose = this.onshow = this.onerror = null;
        this.id = `${Date.now()}-${++next}`;
        live.set(this.id, this);
        if (permission === "granted") post({ show: this.id, title: this.title, body: this.body, tag: this.tag }).catch(() => {});
      }
      close() {
        live.delete(this.id);
        post({ close: this.id }).catch(() => {});
      }
      static get permission() {
        return permission;
      }
      static requestPermission(callback) {
        return post({ request: true }).then((answer) => {
          permission = answer;
          if (typeof callback === "function") callback(answer);
          return answer;
        });
      }
    }
    Object.defineProperty(window, "Notification", { value: Notification, writable: true, configurable: true });
    window.__desktopNotificationClicked = (id) => {
      const n = live.get(id);
      if (!n) return;
      const event = new Event("click");
      if (typeof n.onclick === "function") n.onclick.call(n, event);
      n.dispatchEvent(event);
    };

    // "Look at my screen": the app takes a picture of the main screen and the page gets it as a
    // video stream, which is what it asked for. On the prototype: navigator.mediaDevices
    // isn't there yet this early.
    if (window.MediaDevices) {
      MediaDevices.prototype.getDisplayMedia = async function () {
        let url;
        try {
          url = await window.webkit.messageHandlers.screen.postMessage({});
        } catch (e) {
          throw new DOMException(String((e && e.message) || e), "NotAllowedError");
        }
        const image = new Image();
        image.src = url;
        await image.decode();
        const canvas = document.createElement("canvas");
        canvas.width = image.naturalWidth;
        canvas.height = image.naturalHeight;
        const context = canvas.getContext("2d");
        const draw = () => context.drawImage(image, 0, 0);
        draw();
        const stream = canvas.captureStream(10);
        // A canvas stream sends a frame only when the canvas is drawn, so keep drawing until the page stops it.
        const timer = setInterval(draw, 100);
        for (const track of stream.getTracks()) {
          const stop = track.stop.bind(track);
          track.stop = () => {
            clearInterval(timer);
            stop();
          };
        }
        return stream;
      };
    }
  })();
  """#
}

/// Tells the app where the page's top bars are, so it can move the window from them:
/// WebKit has no -webkit-app-region. Buttons and fields in the bars still take clicks.
/// The setup and loading screens have no top bar, so a strip at the top moves the window there.
let dragRegionScript = #"""
  (() => {
    if (location.origin !== \#(json(origin)) && location.protocol !== "file:") return;
    const BARS = ".sidebar-head, .topbar, .titlebar";
    const STRIP = ".setup, .splash";
    const CONTROLS = 'button, a, input, select, textarea, [role="button"], [contenteditable], .topbar-title';
    const box = (r) => [r.left, r.top, r.width, r.height];
    const shown = (r) => r.width > 0 && r.height > 0;
    let queued = false;
    let last = "";
    const send = () => {
      queued = false;
      const drag = [];
      const noDrag = [];
      for (const bar of document.querySelectorAll(BARS)) {
        const r = bar.getBoundingClientRect();
        if (!shown(r)) continue;
        drag.push(box(r));
        for (const control of bar.querySelectorAll(CONTROLS)) {
          const c = control.getBoundingClientRect();
          if (shown(c)) noDrag.push(box(c));
        }
      }
      if (document.querySelector(STRIP)) drag.push([0, 0, innerWidth, 38]);
      const regions = JSON.stringify({ drag, noDrag });
      if (regions === last) return;
      last = regions;
      window.webkit.messageHandlers.regions.postMessage({ drag, noDrag });
    };
    // A timer rather than an animation frame, which a window behind others never gets.
    const queue = () => {
      if (queued) return;
      queued = true;
      setTimeout(send, 16);
    };
    new MutationObserver(queue).observe(document.documentElement, { subtree: true, childList: true, attributes: true });
    for (const event of ["resize", "transitionend", "animationend"]) addEventListener(event, queue, true);
    queue();
  })();
  """#

func json(_ value: String) -> String {
  let data = try! JSONSerialization.data(withJSONObject: [value])
  return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
}

// MARK: - The window

func rgb(_ hex: Int) -> NSColor {
  let channel = { (shift: Int) -> CGFloat in CGFloat((hex >> shift) & 0xff) / 255 }
  return NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}

let background = NSColor(name: nil) { appearance in
  appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(0x0a0a0b) : rgb(0xf3f3f4)
}

/// Where Electron put the traffic lights in earlier versions of this app: 18 points in, 27 down.
let trafficLights = CGPoint(x: 18, y: 27)

final class MainWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler,
  WKScriptMessageHandlerWithReply, WKDownloadDelegate {
  let window: NSWindow
  let webView: WKWebView
  var onClose: (() -> Void)?
  var onRetry: (() -> Void)?
  /// Where the page's top bars and their controls are, in CSS pixels.
  private(set) var drag: [CGRect] = []
  private(set) var noDrag: [CGRect] = []
  private var monitor: Any?
  private var setup: (text: String, failed: Bool, hasLog: Bool) = ("Starting…", false, false)
  private var setupLoaded = false

  init(notificationPermission: String) {
    let config = WKWebViewConfiguration()
    config.applicationNameForUserAgent = Product.userAgentToken
    config.mediaTypesRequiringUserActionForPlayback = []
    if #available(macOS 12.3, *) { config.preferences.isElementFullscreenEnabled = true }
    let controller = config.userContentController
    controller.addUserScript(WKUserScript(source: pageScript(permission: notificationPermission), injectionTime: .atDocumentStart, forMainFrameOnly: true))
    controller.addUserScript(WKUserScript(source: dragRegionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

    webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820), configuration: config)
    webView.allowsBackForwardNavigationGestures = false
    webView.allowsMagnification = false
    if #available(macOS 12.0, *) { webView.underPageBackgroundColor = background }
    let zoom = UserDefaults.standard.double(forKey: "zoom")
    if zoom > 0 { webView.pageZoom = zoom }

    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                      backing: .buffered, defer: false)
    super.init()
    controller.add(self, name: "regions")
    controller.add(self, name: "app")
    controller.addScriptMessageHandler(self, contentWorld: .page, name: "notify")
    controller.addScriptMessageHandler(self, contentWorld: .page, name: "screen")

    window.title = Product.name
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.backgroundColor = background
    window.minSize = NSSize(width: 760, height: 520)
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.contentView = webView
    window.delegate = self
    window.center()
    window.setFrameAutosaveName("Main")
    webView.navigationDelegate = self
    webView.uiDelegate = self
    layoutTrafficLights()

    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      guard let self, event.window === self.window, self.isDragPoint(event.locationInWindow) else { return event }
      if event.clickCount == 2 {
        self.titleBarDoubleClicked()
      } else {
        self.window.performDrag(with: event)
      }
      return nil
    }
  }

  // MARK: Loading

  func loadApp() {
    setupLoaded = false
    webView.load(URLRequest(url: URL(string: origin)!))
  }

  func loadSetup() {
    setup = ("Starting…", false, false)
    setupLoaded = false
    guard let page = Bundle.main.url(forResource: "setup", withExtension: "html") else { return }
    webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
  }

  func say(_ text: String) {
    setup = (text, false, false)
    if setupLoaded { webView.evaluateJavaScript("window.say && window.say(\(json(text)))") }
  }

  func failed(_ text: String) {
    setup = (text, true, FileManager.default.fileExists(atPath: serverLog.path))
    if setupLoaded { webView.evaluateJavaScript("window.failed && window.failed(\(json(text)), \(setup.hasLog))") }
  }

  var showingSetup: Bool { webView.url?.isFileURL ?? false }

  /// Shows the window once there is something in it, like Electron's ready-to-show.
  private func reveal() {
    guard !window.isVisible else { return }
    window.makeKeyAndOrderFront(nil)
    layoutTrafficLights()
  }

  func revealSoon() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.reveal() }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if webView.url?.isFileURL == true {
      setupLoaded = true
      if setup.failed { failed(setup.text) } else { say(setup.text) }
    }
    reveal()
  }

  /// The page's process can stop (out of memory, for example). Load it again rather than leave a blank window.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if showingSetup { onRetry?() } else { webView.reload() }
  }

  // MARK: Links, downloads and files

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.shouldPerformDownload { return decisionHandler(.download) }
    // Only the window's own page leaves for the browser; frames inside it load as they are.
    guard action.targetFrame?.isMainFrame ?? false, let url = action.request.url else { return decisionHandler(.allow) }
    if isLocal(url) || ["file", "data", "about", "blob"].contains(url.scheme ?? "") { return decisionHandler(.allow) }
    // Links out of the app open in the default browser.
    if ["http", "https", "mailto"].contains(url.scheme ?? "") { system.openExternal(url) }
    decisionHandler(.cancel)
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    decisionHandler(response.canShowMIMEType ? .allow : .download)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") { system.openExternal(url) }
    return nil
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    download.delegate = self
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    download.delegate = self
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                completionHandler: @escaping (URL?) -> Void) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedFilename
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    system.chooseDestination(panel, window) { url in
      // The panel already asked before replacing a file; WebKit won't write over one.
      if let url { try? FileManager.default.removeItem(at: url) }
      completionHandler(url)
    }
  }

  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping ([URL]?) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    system.chooseFiles(panel, window, completionHandler)
  }

  // MARK: alert, confirm and prompt

  private func alert(_ message: String, buttons: [String], field: NSTextField? = nil,
                     done: @escaping (NSApplication.ModalResponse) -> Void) {
    let alert = NSAlert()
    alert.messageText = message
    for title in buttons { alert.addButton(withTitle: title) }
    alert.accessoryView = field
    system.ask(alert, window, done)
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping () -> Void) {
    alert(message, buttons: ["OK"]) { _ in completionHandler() }
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping (Bool) -> Void) {
    alert(message, buttons: ["OK", "Cancel"]) { completionHandler($0 == .alertFirstButtonReturn) }
  }

  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
               initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = defaultText ?? ""
    alert(prompt, buttons: ["OK", "Cancel"], field: field) { completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
  }

  // MARK: The microphone and camera

  @available(macOS 12.0, *)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    let local = origin.protocol == "http" && origin.host == "127.0.0.1" && origin.port == port
    let kinds: [String]
    switch type {
    case .microphone: kinds = ["microphone"]
    case .camera: kinds = ["camera"]
    case .cameraAndMicrophone: kinds = ["camera", "microphone"]
    @unknown default: kinds = ["unknown"]
    }
    decisionHandler(local && kinds.allSatisfy(Product.media.contains) ? .grant : .deny)
  }

  // MARK: Messages from the page

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    switch message.name {
    case "regions":
      guard isLocal(message.frameInfo.request.url) || message.frameInfo.request.url?.isFileURL == true,
            let body = message.body as? [String: Any] else { return }
      let rects = { (key: String) -> [CGRect] in
        (body[key] as? [[Double]] ?? []).compactMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
      }
      drag = rects("drag")
      noDrag = rects("noDrag")
    case "app":
      // The setup screen's buttons.
      guard message.frameInfo.request.url?.isFileURL == true else { return }
      if message.body as? String == "retry" { onRetry?() } else if message.body as? String == "log" { system.openLog() }
    default:
      break
    }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                             replyHandler: @escaping (Any?, String?) -> Void) {
    guard isLocal(message.frameInfo.request.url), let body = message.body as? [String: Any] else { return replyHandler(nil, "Not allowed") }
    if message.name == "screen" {
      system.captureScreen { replyHandler($0, $1) }
      return
    }
    if body["request"] != nil {
      system.notifier.request { replyHandler($0, nil) }
      return
    }
    if let id = body["show"] as? String {
      system.notifier.show(id: id, title: body["title"] as? String ?? "", body: body["body"] as? String ?? "", tag: body["tag"] as? String ?? "")
    } else if let id = body["close"] as? String {
      system.notifier.close(id: id)
    }
    replyHandler(nil, nil)
  }

  func notificationClicked(_ id: String) {
    show()
    webView.evaluateJavaScript("window.__desktopNotificationClicked && window.__desktopNotificationClicked(\(json(id)))")
  }

  // MARK: Moving the window from the top bars

  /// Whether a click at this point (in window coordinates) lands on a top bar rather than on
  /// something in it, or on the traffic lights.
  func isDragPoint(_ point: NSPoint) -> Bool {
    guard let hit = window.contentView?.superview?.hitTest(point), hit === webView || hit.isDescendant(of: webView) else { return false }
    let local = webView.convert(point, from: nil)
    let y = webView.isFlipped ? local.y : webView.bounds.height - local.y
    let css = CGPoint(x: local.x / webView.pageZoom, y: y / webView.pageZoom)
    return drag.contains { $0.contains(css) } && !noDrag.contains { $0.contains(css) }
  }

  private func titleBarDoubleClicked() {
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "Minimize": window.performMiniaturize(nil)
    case "None": break
    default: window.performZoom(nil)
    }
  }

  // MARK: The traffic lights

  /// Puts the traffic lights where earlier versions had them, the way Electron does it:
  /// the title bar grows to the buttons' height plus the margin above and below them.
  func layoutTrafficLights() {
    guard !window.styleMask.contains(.fullScreen),
          let close = window.standardWindowButton(.closeButton),
          let minimize = window.standardWindowButton(.miniaturizeButton),
          let zoom = window.standardWindowButton(.zoomButton),
          let container = close.superview?.superview
    else { return }
    let gap = minimize.frame.minX - close.frame.maxX
    var frame = container.frame
    frame.size.height = close.frame.height + 2 * trafficLights.y
    frame.origin.y = window.frame.height - frame.height
    container.frame = frame
    var x = trafficLights.x
    for button in [close, minimize, zoom] {
      button.setFrameOrigin(NSPoint(x: x, y: trafficLights.y))
      x += button.frame.width + gap
    }
  }

  func windowDidResize(_ notification: Notification) { layoutTrafficLights() }
  func windowDidExitFullScreen(_ notification: Notification) { layoutTrafficLights() }
  func windowDidBecomeKey(_ notification: Notification) { layoutTrafficLights() }
  func windowDidResignKey(_ notification: Notification) { layoutTrafficLights() }
  func windowDidChangeScreen(_ notification: Notification) { layoutTrafficLights() }

  // MARK: Showing and closing

  func show() {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func windowWillClose(_ notification: Notification) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    webView.stopLoading()
    // The page's handlers hold this object; let it go.
    let controller = webView.configuration.userContentController
    controller.removeAllScriptMessageHandlers()
    onClose?()
  }

  // MARK: Zoom

  func setZoom(_ zoom: CGFloat) {
    webView.pageZoom = min(3, max(0.5, zoom))
    UserDefaults.standard.set(Double(webView.pageZoom), forKey: "zoom")
  }
}

// MARK: - The app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  var main: MainWindow?
  private var opening = false
  private var notificationPermission = "default"

  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.register(defaults: ["WebContinuousSpellCheckingEnabled": true])
    NSApp.mainMenu = makeMenu()
    system.notifier.clicked = { [weak self] id in
      guard let self else { return }
      if let main = self.main { main.notificationClicked(id) } else { self.open() }
    }
    // The page reads Notification.permission without waiting, so know it before the first page loads.
    var asked = false
    let go = { [weak self] in
      guard !asked else { return }
      asked = true
      self?.open()
    }
    system.notifier.permission { [weak self] in self?.notificationPermission = $0; go() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { go() }
  }

  /// Clicking the Dock icon or opening the app again (the command does) shows the window.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if let main { main.show() } else { open() }
    return true
  }

  /// Closing the window keeps the app in the Dock, like other Mac apps.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationWillTerminate(_ notification: Notification) { stopServerIfStarted() }

  func makeWindow() -> MainWindow {
    let main = MainWindow(notificationPermission: notificationPermission)
    main.onClose = { [weak self] in self?.main = nil }
    main.onRetry = { [weak self] in self?.open() }
    self.main = main
    return main
  }

  func open() {
    guard !opening else { return }
    opening = true
    Task { @MainActor in
      await show()
      opening = false
    }
  }

  @MainActor
  private func show() async {
    let main = self.main ?? makeWindow()
    main.revealSoon()
    if await running() { return main.loadApp() }
    main.loadSetup()
    do {
      if !FileManager.default.fileExists(atPath: serverScript.path) {
        main.say("Setting up \(Product.name). This takes a minute the first time.")
        try await system.install { main.say($0) }
      }
      if !(await running()) {
        main.say("Starting \(Product.name)…")
        try system.launchServer()
      }
      // The first start can be slow while macOS checks the new files.
      guard await waitUntilRunning(seconds: 120) else { throw Failure("\(Product.name) didn't start.") }
      main.loadApp()
    } catch {
      main.failed(error.localizedDescription)
    }
  }

  // MARK: Menu

  private func makeMenu() -> NSMenu {
    let menu = NSMenu()
    func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let sub = NSMenu(title: title)
      items.forEach(sub.addItem)
      item.submenu = sub
      menu.addItem(item)
      return sub
    }
    func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      return item
    }
    let name = Product.name
    let services = item("Services", nil)
    services.submenu = NSMenu(title: "Services")
    NSApp.servicesMenu = services.submenu
    _ = submenu(name, [
      item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
      .separator(),
      services,
      .separator(),
      item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
      item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
      .separator(),
      item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
    ])
    let spelling = item("Spelling and Grammar", nil)
    spelling.submenu = NSMenu(title: "Spelling and Grammar")
    spelling.submenu?.addItem(item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))))
    spelling.submenu?.addItem(item("Check Grammar With Spelling", #selector(NSTextView.toggleGrammarChecking(_:))))
    _ = submenu("Edit", [
      item("Undo", Selector(("undo:")), "z"),
      item("Redo", Selector(("redo:")), "z", [.command, .shift]),
      .separator(),
      item("Cut", #selector(NSText.cut(_:)), "x"),
      item("Copy", #selector(NSText.copy(_:)), "c"),
      item("Paste", #selector(NSText.paste(_:)), "v"),
      item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
      item("Delete", #selector(NSText.delete(_:))),
      item("Select All", #selector(NSText.selectAll(_:)), "a"),
      .separator(),
      spelling,
    ])
    _ = submenu("View", [
      item("Reload", #selector(reload(_:)), "r"),
      .separator(),
      item("Actual Size", #selector(actualSize(_:)), "0"),
      item("Zoom In", #selector(zoomIn(_:)), "="),
      item("Zoom Out", #selector(zoomOut(_:)), "-"),
      .separator(),
      item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
    ])
    let window = submenu("Window", [
      item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
      item("Zoom", #selector(NSWindow.performZoom(_:))),
      item("Close", #selector(NSWindow.performClose(_:)), "w"),
      .separator(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
    ])
    NSApp.windowsMenu = window
    let help = submenu("Help", [item("\(name) Website", #selector(openWebsite(_:)))])
    NSApp.helpMenu = help
    return menu
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(reload(_:)), #selector(actualSize(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)): return main != nil
    default: return true
    }
  }

  @objc func reload(_ sender: Any?) {
    guard let main else { return }
    if main.showingSetup { open() } else { main.webView.reload() }
  }

  @objc func actualSize(_ sender: Any?) { main?.setZoom(1) }
  @objc func zoomIn(_ sender: Any?) { main.map { $0.setZoom($0.webView.pageZoom * 1.1) } }
  @objc func zoomOut(_ sender: Any?) { main.map { $0.setZoom($0.webView.pageZoom / 1.1) } }
  @objc func openWebsite(_ sender: Any?) { system.openExternal(Product.website) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
#if SELFTEST
SelfTest.start(delegate)
#endif
app.run()
