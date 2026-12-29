import AppKit
import CryptoKit

@MainActor
final class Account: ObservableObject {
  @Published var secrets = Secrets()
  @Published var notice = ""
  @Published var busy = false
  @Published var checking = false
  @Published var authorizedTest = ""
  @Published var lastTime = ""
  @Published var models = [Choice]()
  @Published var halted = false
  @Published var firstUse = false
  var stopRequests: () -> Void = {}
  private let vault = Vault()
  private var blocked = false
  @Published private var callback: Loopback?
  @Published private(set) var renewal: Task<Profile, Error>?
  private var loginJob: Task<Void, Never>?
  private var waiting: Task<Void, Never>?
  private var loginID = UUID()
  var canCancelLogin: Bool { callback != nil && busy }
  var generation = UUID()
  var current: Profile? { secrets.active }
  var selection: Choice? { models.first { $0.id == current?.model } }
  var canTranslate: Bool {
    !blocked && current?.signedIn == true && current?.granted == true
      && selection?.menu.contains(current?.effort ?? "") == true && !halted
  }
  var state: String {
    guard let p = current, p.signedIn else { return "请使用 ChatGPT 登录" }
    guard p.granted else { return "已登录，尚未允许使用订阅" }
    if halted { return "已暂停，请检查用量后刷新" }
    if models.isEmpty { return "等待获取模型列表" }
    return canTranslate ? "已授权" : "请重新选择模型和推理强度"
  }
  func restore() {
    do {
      secrets = try vault.load()
      if current?.granted == true { Task { await self.catalog() } }
    } catch {
      blocked = true
      notice = message(error)
    }
  }
  func change(_ f: (inout Secrets) -> Void) throws {
    guard !blocked else { throw Problem("请先恢复钥匙串访问。") }
    var next = secrets
    f(&next)
    #if !TESTING
      try vault.save(next)
    #endif
    secrets = next
  }
  func report(_ e: Error) {
    notice = message(e)
    if notice.hasPrefix("已达到应用") { halted = true }
  }
  func invalidate() {
    generation = UUID()
    stopRequests()
    renewal?.cancel()
    renewal = nil
    models = []
    authorizedTest = ""
    notice = ""
    lastTime = ""
    halted = false
  }
  func stopLogin() {
    loginID = UUID()
    callback?.stop()
    callback = nil
    waiting?.cancel()
    waiting = nil
    loginJob?.cancel()
    loginJob = nil
    busy = false
  }
  func login(_ id: String = "") {
    guard !busy, !checking, renewal == nil else { return }
    do { try change { _ in } } catch {
      report(error)
      return
    }
    busy = true
    notice = "请在系统浏览器中完成登录并确认用量授权。"
    let uid = UUID()
    loginID = uid
    let web = Loopback()
    callback = web
    var session: Authorization?
    let client = id.isEmpty ? secrets.pendingID : id
    let host = secrets.host
    web.listen(
      ready: { [weak self] result in
        guard let self, self.loginID == uid else { return }
        do {
          let port = try result.get()
          let auth = Authorization(
            client: client, redirect: "http://127.0.0.1:\(port)/auth/callback", host: host,
            forceConsent: self.secrets.profiles.contains {
              $0.id == client && $0.signedIn && !$0.granted
            })
          session = auth
          guard NSWorkspace.shared.open(auth.loginURL()) else { throw Problem("打开浏览器失败，请检查默认浏览器。") }
        } catch {
          self.stopLogin()
          self.report(error)
        }
      },
      handler: { [weak self] req, peer in
        guard let self, self.loginID == uid, req.method == "GET", let auth = session,
          req.path.hasPrefix("/auth/callback?")
        else {
          peer.deny()
          return
        }
        guard
          URLComponents(string: req.path)?.queryItems?.first(where: { $0.name == "state" })?.value
            == auth.state
        else {
          peer.deny()
          return
        }
        session = nil
        self.waiting?.cancel()
        do {
          let (issued, code) = try auth.extract(req.path)
          if client.isEmpty { try self.change { $0.pendingID = issued } }
          peer.page("已返回 LingoDock · 译桥。请切回助手查看授权结果，可以关闭此页。")
          self.notice = "正在验证账号和授权…"
          self.loginJob = Task {
            defer {
              if self.loginID == uid {
                self.busy = false
                self.callback?.stop()
                self.callback = nil
              }
            }
            do {
              var p = try await auth.exchange(id: issued, code: code)
              try Task.checkCancellation()
              guard self.loginID == uid else { return }
              if let old = self.secrets.profiles.first(where: { $0.id == issued }) {
                guard old.subject == p.subject else { throw Identity.invalid }
                p.model = old.model
                p.effort = old.effort
              }
              self.invalidate()
              try self.change {
                $0.profiles.removeAll { $0.id == issued }
                $0.profiles.append(p)
                $0.activeID = issued
                if $0.pendingID == issued { $0.pendingID = "" }
              }
              NSApp.activate(ignoringOtherApps: true)
              if p.granted {
                if !UserDefaults.standard.bool(forKey: "hasShownUsage") {
                  self.firstUse = true
                  UserDefaults.standard.set(true, forKey: "hasShownUsage")
                }
                await self.catalog()
              } else {
                self.notice = "已确认身份。请重新授权并允许译桥使用订阅额度。"
              }
            } catch { if self.loginID == uid { self.report(error) } }
          }
        } catch {
          peer.page("授权未完成。请返回译桥。")
          self.notice = message(error)
          self.busy = false
          self.callback = nil
          Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            web.stop()
          }
        }
      })
    waiting = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: 600_000_000_000) } catch { return }
      guard let self, self.loginID == uid else { return }
      self.stopLogin()
      self.notice = "本次登录已过期，请重新登录。"
    }
  }
  func credential() async throws -> Profile {
    guard let p = current, p.signedIn, p.granted else { throw Problem("请打开译桥，登录并允许使用 ChatGPT 订阅。") }
    if p.expires.timeIntervalSinceNow > 90 { return p }
    if let existing = renewal { return try await existing.value }
    guard !p.refresh.isEmpty else { throw Problem("登录已过期，请重新授权。") }
    let epoch = generation
    let work = Task<Profile, Error> {
      let d = try await Cloud.read(
        Cloud.form(
          "token",
          [
            "grant_type": "refresh_token", "client_id": p.id, "refresh_token": p.refresh,
            "resource": Cloud.resource,
          ]))
      try Task.checkCancellation()
      guard let token = d["access_token"] as? String, !token.isEmpty, self.generation == epoch,
        self.current?.id == p.id
      else { throw Identity.invalid }
      var fresh = p
      fresh.access = token
      fresh.refresh = d["refresh_token"] as? String ?? p.refresh
      fresh.expires = Date().addingTimeInterval(d["expires_in"] as? Double ?? 3600)
      if let scopes = d["scope"] as? String {
        fresh.granted = scopes.split(separator: " ").contains("chatgpt.tokens.use.direct")
      }
      try self.change { state in
        if let i = state.profiles.firstIndex(where: { $0.id == p.id }) { state.profiles[i] = fresh }
      }
      guard fresh.granted else { throw Problem("用量授权已撤销，请重新登录。") }
      return fresh
    }
    renewal = work
    defer { if generation == epoch { renewal = nil } }
    return try await work.value
  }
  func catalog() async {
    let epoch = generation
    do {
      let p = try await credential()
      let result = try await Cloud.read(Cloud.apiRequest("/models", access: p.access))
      guard generation == epoch else { return }
      models = Choice.catalog(result)
      halted = false
      if models.isEmpty { throw Problem("当前账号没有可用模型，请检查订阅权限。") }
      notice = canTranslate ? "" : "当前配置不可用，请在下方选择可用的模型和推理强度。"
    } catch { if epoch == generation { report(error) } }
  }
  func choose(_ model: String, _ level: String) {
    guard !busy, !checking, renewal == nil, let id = current?.id,
      let entry = models.first(where: { $0.id == model }), entry.menu.contains(level)
    else { return }
    do {
      stopRequests()
      generation = UUID()
      authorizedTest = ""
      lastTime = ""
      try change { s in
        if let i = s.profiles.firstIndex(where: { $0.id == id }) {
          s.profiles[i].model = model
          s.profiles[i].effort = level
        }
      }
      notice = ""
    } catch { report(error) }
  }
  func select(_ id: String) {
    guard !busy, !checking, renewal == nil, let p = secrets.profiles.first(where: { $0.id == id })
    else { return }
    invalidate()
    do {
      try change { $0.activeID = id }
      if p.signedIn && p.granted { Task { await self.catalog() } }
    } catch { report(error) }
  }
  func logout() async {
    guard !busy, renewal == nil, let p = current else { return }
    busy = true
    invalidate()
    defer { busy = false }
    var revoked = p.refresh.isEmpty
    if !p.refresh.isEmpty {
      for _ in 0..<2 {
        var r = Cloud.form(
          "revoke", ["token": p.refresh, "token_type_hint": "refresh_token", "client_id": p.id])
        r.timeoutInterval = 7
        if let (_, response) = try? await Cloud.session.data(for: r),
          let h = response as? HTTPURLResponse
        {
          if h.statusCode == 200 {
            revoked = true
            break
          }
          if h.statusCode < 500 { break }
        }
        try? await Task.sleep(nanoseconds: 650_000_000)
      }
    }
    do {
      try change { s in
        if let i = s.profiles.firstIndex(where: { $0.id == p.id }) {
          s.profiles[i].access = ""
          s.profiles[i].refresh = ""
          s.profiles[i].identity = ""
          s.profiles[i].granted = false
        }
      }
      notice = revoked ? "已退出，已清除本机令牌。" : "已在本机退出，远端撤销未确认，请前往 ChatGPT 设置断开连接。"
    } catch {
      blocked = true
      report(error)
    }
  }
  func run(_ source: Translation, onDelta: (String) -> Void) async throws -> String {
    let epoch = generation
    guard !blocked, canTranslate, !busy else { throw Problem("请打开译桥检查设置。\(state)") }
    let start = ProcessInfo.processInfo.systemUptime
    let p = try await credential()
    try Task.checkCancellation()
    guard epoch == generation else { throw CancellationError() }
    var first: TimeInterval?
    let text = try await source.run(p) { s in
      if first == nil { first = ProcessInfo.processInfo.systemUptime - start }
      if epoch == self.generation && !Task.isCancelled { onDelta(s) }
    }
    guard epoch == generation, !Task.isCancelled else { throw CancellationError() }
    let total = ProcessInfo.processInfo.systemUptime - start
    lastTime = String(format: "首段 %.2f 秒   ·   完成 %.2f 秒", first ?? total, total)
    return text
  }
  // Only these public samples can be retained on screen after a diagnostic.
  static let samples = [
    ("The train will arrive ten minutes late.", "en", "zh-Hans"),
    ("Please close the window.", "en", "zh-Hans"),
    ("今天下午的会议推迟到了三点。", "zh-Hans", "en"),
    (
      "The update fixes an issue that caused the app to stop responding when switching between windows.",
      "en", "zh-Hans"
    ),
    ("Please save your changes before closing this document.", "en", "zh-Hans"),
    (
      "When the network connection is interrupted, the application automatically saves a local copy of your work. Once you reconnect, it will sync your changes in the background without interrupting your current session.",
      "en", "zh-Hans"
    ),
  ]
  func test(batch: Bool = false) async {
    guard !checking, !busy, canTranslate else { return }
    checking = true
    authorizedTest = ""
    notice = ""
    let epoch = generation
    defer { checking = false }
    do {
      for (index, sample) in Account.samples.prefix(batch ? Account.samples.count : 1).enumerated()
      {
        try Task.checkCancellation()
        guard epoch == generation else { return }
        let t = try Translation(["text": sample.0, "from": sample.1, "to": sample.2])
        let s = try await run(t) { _ in }
        guard epoch == generation else { return }
        if batch {
          if !authorizedTest.isEmpty { authorizedTest += "\n\n" }
          authorizedTest += "\(index+1) · \(lastTime)\n\(s)"
        } else {
          authorizedTest = s
        }
      }
    } catch { if epoch == generation { report(error) } }
  }
}
