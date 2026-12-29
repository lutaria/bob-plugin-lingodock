import CryptoKit
import Foundation
import Security

// This executable only exists in the test build. It never loads the user's vault.
@main struct Checks {
  static func reject(_ fn: () throws -> Void) {
    do {
      try fn()
      fatalError("Invalid input accepted")
    } catch {}
  }
  static func respond(_ d: Object) throws {
    var data = try json(d)
    data.append(10)
    FileHandle.standardOutput.write(data)
  }
  @MainActor static func checkCode(_ acc: Account) async throws {
    let auth = Authorization(
      client: "", redirect: "http://127.0.0.1:15220/auth/callback", host: acc.secrets.host)
    let login = URLComponents(url: auth.loginURL(), resolvingAgainstBaseURL: false)!
    func field(_ key: String) -> String? { login.queryItems?.first { $0.name == key }?.value }
    precondition(login.scheme == "https" && login.host == "auth.openai.com")
    precondition(
      field("client_id") == "dynamic_agent_client" && field("agent_name_hint") == "LingoDock")
    precondition(
      field("state") == auth.state && field("nonce") == auth.nonce && auth.nonce != auth.state)
    precondition(
      field("code_challenge") == Data(SHA256.hash(data: Data(auth.verifier.utf8))).base64url)
    precondition(field("code_challenge_method") == "S256" && field("code_verifier") == nil)
    let back = "/auth/callback?state=" + auth.state + "&code=fixture"
    reject { _ = try auth.extract(back) }
    reject { _ = try auth.extract(back + "&client_id=test&error=access_denied") }
    reject { _ = try auth.extract(back + "&client_id=test&state=other") }
    reject { _ = try auth.extract("/auth/callback?state=wrong&client_id=test&code=fixture") }
    let first = try auth.extract(back + "&client_id=test")
    precondition(first.0 == "test" && first.1 == "fixture")
    let again = Authorization(client: "test", redirect: auth.redirect, host: auth.host)
    let next = "/auth/callback?state=" + again.state + "&code=fixture"
    reject { _ = try again.extract(next + "&client_id=other") }
    reject { _ = try again.extract(next + "&client_id=test&client_id=other") }
    let reused = try again.extract(next)
    precondition(reused.0 == "test" && !again.loginURL().absoluteString.contains("agent_name_hint"))
    let claims: Object = [
      "iss": Cloud.issuer, "sub": "example", "aud": "test", "nonce": auth.nonce,
      "exp": Date().timeIntervalSince1970 + 180,
    ]
    _ = try Identity.claims(claims, client: "test", nonce: auth.nonce)
    for (key, value)
      in (["iss": "other", "aud": "other", "nonce": "other", "sub": "", "exp": 1.0, "azp": "other"]
      as Object)
    {
      var c = claims
      c[key] = value
      reject { _ = try Identity.claims(c, client: "test", nonce: auth.nonce) }
    }
    reject { _ = try Identity.publicKey([:]) }
    let p = Profile(
      id: "test", subject: "example", label: "Test", access: randomKey(), refresh: "", identity: "",
      expires: Date().addingTimeInterval(600), granted: true)
    let t = try Translation(["from": "en", "to": "zh-Hans", "text": "Keep foo\n%1 🚆"])
    let req = try t.request(p)
    precondition(
      req.url?.absoluteString == "https://api.openai.com/v1/responses" && req.httpMethod == "POST")
    let body = try object(req.httpBody!)
    precondition(
      body["model"] as? String == "gpt-6.3-astra"
        && (body["reasoning"] as? Object)?["effort"] as? String == "low")
    precondition(body["store"] as? Bool == false && body["stream"] as? Bool == true)
    precondition(
      body["tools"] == nil && body["previous_response_id"] == nil
        && (body["input"] as? [Object])?.count == 1)
    var denied = p
    denied.granted = false
    reject { _ = try t.request(denied) }
    reject {
      _ = try Translation(["from": "en", "to": "fr", "text": String(repeating: "x", count: 20001)])
    }
    reject { _ = try Translation(["from": "en", "to": "fr", "text": " "]) }
    reject { _ = try Translation(["from": "en", "to": "bad lang", "text": "a"]) }
    var s = StreamResult()
    _ = try s.consume(json(["type": "response.output_text.delta", "delta": "保留%1"]))
    reject { _ = try s.finish() }
    for event in [
      "response.incomplete", "response.failed", "response.refusal.done", "error",
      "response.completed",
    ] {
      reject { _ = try s.consume(json(["type": event])) }
    }
    _ = try s.consume(json(["type": "response.completed", "response": ["status": "completed"]]))
    let full = try s.finish()
    precondition(full == "保留%1")
    let cat = Choice.catalog([
      "models": [
        [
          "visibility": "list", "slug": "gpt-6.3-astra", "display_name": "Astra",
          "supported_reasoning_levels": [["effort": "low"]],
        ], ["visibility": "hide", "slug": "none"], ["slug": "unspecified"],
        ["visibility": "list", "slug": "gpt-6.3-astra"],
      ]
    ])
    precondition(cat.count == 1 && cat[0].name == "Astra" && cat[0].menu == ["", "low"])
    let good = Data(
      "POST /v1/check HTTP/1.1\r\nHost: 127.0.0.1:1234\r\nContent-Length: 2\r\n\r\n{}".utf8)
    let value = try LocalRequest.parse(good, port: 1234, limit: 100)
    precondition(value?.path == "/v1/check")
    reject { _ = try LocalRequest.parse(good, port: 5678, limit: 100) }
    reject { _ = try LocalRequest.parse(good, port: 1234, limit: 1) }
    reject { _ = try LocalRequest.parse(good + good, port: 1234, limit: 1000) }
    let head = "POST /v1/translate HTTP/1.1\r\nHost: 127.0.0.1:1234\r\n"
    for invalid in [
      "Content-Length: -1", "Content-Length: 0\r\nContent-Length: 0", "Transfer-Encoding: chunked",
      "Host: example.com",
    ] {
      reject {
        _ = try LocalRequest.parse(Data((head + invalid + "\r\n\r\n").utf8), port: 1234, limit: 500)
      }
    }
    let acc2 = Account()
    var second = p
    second.model = "sample"
    try acc2.change {
      $0.profiles = [p]
      $0.activeID = p.id
    }
    acc2.models = cat
    precondition(acc2.canTranslate)
    acc2.choose("missing", "high")
    precondition(acc2.selection?.name == "Astra")
    acc2.report(
      Cloud.responseError(429, ["error": ["code": "subscription_sharing_usage_limit_exceeded"]]))
    precondition(!acc2.canTranslate)
    let t1 = acc2.generation
    acc2.invalidate()
    precondition(acc2.generation != t1 && !acc2.canTranslate)
    try acc2.change { $0.profiles = [second] }
    acc2.models = cat
    precondition(!acc2.canTranslate)
    await acc2.logout()
    precondition(acc2.current?.signedIn == false && !acc2.canTranslate)
  }
  @MainActor static func main() async throws {
    let acc = Account()
    try await checkCode(acc)
    try await checkNetwork()
    let b = Bridge(acc)
    b.fixture = true
    func start(port: UInt16 = 0) async throws {
      b.start(port: port)
      for _ in 0..<150 {
        if b.ready { break }
        try await Task.sleep(nanoseconds: 20_000_000)
      }
      guard b.ready && b.server.port != 0 else {
        FileHandle.standardError.write(Data("Unable to rebind test listener\n".utf8))
        exit(1)
      }
    }
    try await start()
    let collision = Bridge(Account())
    collision.start(port: b.server.port)
    try await Task.sleep(nanoseconds: 650_000_000)
    guard !collision.ready && collision.status.contains("端口") else {
      FileHandle.standardError.write(Data("Duplicate listener allowed\n".utf8))
      exit(1)
    }
    collision.server.stop()
    func install(_ lifetime: Double) throws {
      let seed = randomKey()
      try acc.change {
        $0.bootstrap = seed
        $0.deadline = Date().addingTimeInterval(lifetime)
      }
      try respond(["port": Int(b.server.port), "ticket": seed])
    }
    try install(1800)
    for try await line in FileHandle.standardInput.bytes.lines {
      switch line {
      case "revoke":
        try b.revoke()
        try respond(["ok": true])
      case "expired": try install(-1)
      case "new": try install(1800)
      case "restart":
        let port = b.server.port
        b.server.stop()
        try await start(port: port)
        try respond(["port": Int(b.server.port)])
      case "end":
        b.server.stop()
        return
      default: fatalError("Unknown fixture command")
      }
    }
  }
}
