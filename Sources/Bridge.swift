import AppKit
import CryptoKit
import ServiceManagement

enum MAC {
  static func sign(_ text: String, _ key: String) -> String {
    HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(key.utf8)))
      .map { String(format: "%02x", $0) }.joined()
  }
  static func matches(_ proof: String, _ text: String, _ key: String) -> Bool {
    guard !key.isEmpty, proof.utf8.count == 64 else { return false }
    let expected = sign(text, key)
    return zip(proof.utf8, expected.utf8).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
  }
}
@MainActor final class Bridge: ObservableObject {
  nonisolated static let port: UInt16 = 49368
  let account: Account
  let server = Loopback()
  @Published var autostart = SMAppService.mainApp.status == .enabled
  @Published var removal = false
  @Published var uninstall = false
  @Published var ready = false
  @Published var status = "正在启动本机服务…"
  @Published var paired = false
  private var tickets = [String: Date]()
  private var active = [UUID: Peer]()
  private var tempDir: URL?
  private var installerTask: Task<Void, Never>?
  private var startup: Task<Void, Never>?
  #if TESTING
    var fixture = false
  #endif
  init(_ a: Account) {
    account = a
    account.stopRequests = { [weak self] in self?.stopActive() }
  }
  func stopActive() {
    tickets.removeAll()
    for peer in Array(active.values) { peer.job?.cancel() }
  }
  func start(port: UInt16 = Bridge.port, retry: Bool = true) {
    startup?.cancel()
    ready = false
    status = "正在启动本机服务…"
    server.listen(
      port: port,
      ready: { [weak self] result in
        guard let self else { return }
        switch result {
        case .success:
          self.ready = true
          self.paired = !self.account.secrets.pairKey.isEmpty
          self.status = self.paired ? "已与 Bob 配对。完成上方授权后即可翻译。" : "安装插件后，请在 Bob 中添加服务并点击「验证」。"
        case .failure(let e):
          self.ready = false
          guard retry else {
            self.status = message(e)
            return
          }
          // Network.framework may release a listener asynchronously during a restart.
          self.startup = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            self?.start(port: port, retry: false)
          }
        }
      }, handler: { [weak self] req, peer in self?.receive(req, peer: peer) })
  }
  func revoke() throws {
    try account.change {
      $0.pairKey = ""
      $0.bootstrap = ""
      $0.deadline = .distantPast
    }
    stopActive()
    paired = false
    status = "配对已解除。需要时可重新安装插件。"
    cleanup()
  }
  func cleanup() {
    installerTask?.cancel()
    if let dir = tempDir {
      try? FileManager.default.removeItem(at: dir)
      tempDir = nil
    }
  }
  func install() {
    guard ready, let source = Bundle.main.resourceURL?.appendingPathComponent("Plugin") else {
      return
    }
    guard
      let bob = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.hezongyidev.Bob")
    else {
      status = "请先安装 Bob，然后重试。"
      return
    }
    do {
      cleanup()
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "LingoDock-" + UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      tempDir = dir
      let bootstrap = randomKey()
      let archive = dir.appendingPathComponent("LingoDock.bobplugin")
      for file in ["info.json", "main.js", "icon.png"] {
        let url = source.appendingPathComponent(file)
        if file == "icon.png" && !FileManager.default.fileExists(atPath: url.path) { continue }
        try FileManager.default.copyItem(at: url, to: dir.appendingPathComponent(file))
      }
      try json(["ticket": bootstrap]).write(
        to: dir.appendingPathComponent("install.json"), options: .atomic)
      let zip = Process()
      zip.currentDirectoryURL = dir
      zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
      zip.arguments =
        ["-q", "-X", archive.path, "info.json", "main.js", "install.json"]
        + (FileManager.default.fileExists(atPath: dir.appendingPathComponent("icon.png").path)
          ? ["icon.png"] : [])
      try zip.run()
      zip.waitUntilExit()
      guard zip.terminationStatus == 0 else { throw Problem("插件打包失败。") }
      try account.change {
        $0.bootstrap = bootstrap
        $0.deadline = Date().addingTimeInterval(1800)
      }
      status = "在 Bob 的「翻译 → 服务」点 ＋ 添加译桥，保存后点击「验证」。"
      NSWorkspace.shared.open(
        [archive], withApplicationAt: bob, configuration: NSWorkspace.OpenConfiguration()
      ) { [weak self] _, error in
        if error != nil { Task { @MainActor in self?.status = "Bob 未能导入插件，请重新尝试。" } }
      }
      installerTask = Task { [weak self] in
        do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
        self?.cleanup()
      }
    } catch {
      cleanup()
      status = message(error)
    }
  }
  private func receive(_ req: LocalRequest, peer: Peer) {
    guard req.method == "POST", req.headers["origin"] == nil, req.headers["referer"] == nil,
      req.headers["content-type"]?.lowercased().split(separator: ";").first == "application/json",
      let body = try? object(req.body)
    else {
      peer.deny()
      return
    }
    switch req.path {
    case "/v1/pair":
      let s = account.secrets
      guard Date() < s.deadline, let client = body["client"] as? String,
        (12...100).contains(client.count),
        MAC.matches(body["proof"] as? String ?? "", "pair|" + client, s.bootstrap)
      else {
        peer.deny()
        return
      }
      let salt = randomKey()
      let key = MAC.sign("key|" + client + "|" + salt, s.bootstrap)
      do {
        try account.change {
          $0.pairKey = key
          $0.bootstrap = ""
          $0.deadline = .distantPast
        }
        stopActive()
        cleanup()
        paired = true
        status = "已与 Bob 配对。"
        peer.reply(["salt": salt, "proof": MAC.sign("accepted|" + client, key)])
      } catch { peer.deny() }
    case "/v1/challenge":
      let key = account.secrets.pairKey
      guard let client = body["client"] as? String, (12...100).contains(client.count),
        MAC.matches(body["proof"] as? String ?? "", "hello|" + client, key)
      else {
        peer.deny()
        return
      }
      tickets = tickets.filter { $0.value > Date() }
      guard tickets.count < 64 else {
        peer.deny()
        return
      }
      let nonce = randomKey()
      tickets[nonce] = Date().addingTimeInterval(20)
      peer.reply(["nonce": nonce, "proof": MAC.sign("server|" + client + "|" + nonce, key)])
    case "/v1/translate", "/v1/check":
      guard let nonce = body["nonce"] as? String, let payload = body["payload"] as? String,
        let expiry = tickets.removeValue(forKey: nonce), expiry > Date(),
        MAC.matches(
          body["proof"] as? String ?? "", req.path + "|" + nonce + "|" + payload,
          account.secrets.pairKey)
      else {
        peer.deny()
        return
      }
      if req.path == "/v1/check" {
        status = "已通过 Bob 的本机连接验证。"
        peer.reply(["ok": true, "ready": account.canTranslate, "status": account.state])
        return
      }
      peer.header("application/x-ndjson; charset=utf-8")
      guard active.count < 4 else {
        peer.event(["error": "翻译任务较多，请稍后重试。"], end: true)
        return
      }
      let id = UUID()
      active[id] = peer
      peer.job = Task { [weak self] in
        guard let self else { return }
        let epoch = self.account.generation
        defer { self.active[id] = nil }
        do {
          let source = try Translation(object(Data(payload.utf8)))
          #if TESTING
            if self.fixture {
              peer.event(["delta": "测试"])
              peer.event(["delta": "通过"])
              peer.event(["result": "测试通过"], end: true)
              return
            }
          #endif
          let answer = try await self.account.run(source) { peer.event(["delta": $0]) }
          peer.event(["result": answer], end: true)
        } catch {
          if !Task.isCancelled && epoch == self.account.generation { self.account.report(error) }
          peer.event(["error": message(error)], end: true)
        }
      }
    default: peer.deny()
    }
  }
}
