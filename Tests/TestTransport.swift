import Foundation
import Security

// No request from a test build may escape to the live OpenAI service.
final class TestTransport: URLProtocol, @unchecked Sendable {
  static let lock = NSLock()
  static var plan = [String: [Result<(Int, Data), Error>]]()
  static var counts = [String: Int]()
  static func stub(_ url: String, _ data: Data, _ status: Int = 200) {
    lock.lock()
    defer { lock.unlock() }
    plan[url, default: []].append(.success((status, data)))
  }
  static func offline(_ url: String) {
    lock.lock()
    defer { lock.unlock() }
    plan[url, default: []].append(.failure(URLError(.notConnectedToInternet)))
  }
  static func count(_ url: String) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return counts[url] ?? 0
  }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let name = url.absoluteString
    Self.lock.lock()
    precondition(Self.plan[name]?.isEmpty == false, "Unexpected network call during offline tests")
    let result = Self.plan[name]!.removeFirst()
    Self.counts[name, default: 0] += 1
    Self.lock.unlock()
    switch result {
    case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
    case .success(let (status, data)):
      let type = name.hasSuffix("/responses") ? "text/event-stream" : "application/json"
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }
  override func stopLoading() {}
}

extension Checks {
  @MainActor static func checkNetwork() async throws {
    let a = Account()
    let auth = Authorization(
      client: "", redirect: "http://127.0.0.1:51234/auth/callback", host: a.secrets.host)
    let tokens = Cloud.issuer + "/api/accounts/oauth/token"
    let revoked = Cloud.issuer + "/api/accounts/oauth/revoke"
    let jwks = Cloud.issuer + "/.well-known/jwks.json"
    let catalog = Cloud.api + "/models"
    let responses = Cloud.api + "/responses"
    // Use a new nonpersistent test key and a local mock issuer for each run.
    let attrs =
      [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA as Any,
        kSecAttrKeySizeInBits as String: 2048,
      ] as CFDictionary
    let key = SecKeyCreateRandomKey(attrs, nil)!
    let publicBytes = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
    // PKCS#1 public representation produced by Security for a 2048-bit RSA key.
    precondition(publicBytes.count == 270 && publicBytes.suffix(5) == Data([2, 3, 1, 0, 1]))
    let publicJWK = try json([
      "keys": [
        [
          "kid": "local", "kty": "RSA", "alg": "RS256", "use": "sig",
          "n": publicBytes.subdata(in: 9..<265).base64url, "e": "AQAB",
        ]
      ]
    ])
    let header = try json(["kid": "local", "alg": "RS256"]).base64url
    let claims = try json([
      "iss": Cloud.issuer, "aud": "one", "sub": "account1", "nonce": auth.nonce,
      "exp": Date().timeIntervalSince1970 + 300,
    ]).base64url
    let input = header + "." + claims
    let signature =
      SecKeyCreateSignature(
        key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)! as Data
    let jwt = input + "." + signature.base64url
    TestTransport.stub(jwks, publicJWK)
    TestTransport.stub(
      tokens,
      try json([
        "access_token": randomKey(), "refresh_token": randomKey(), "id_token": jwt, "expires_in": 1,
        "scope": "openid resource.invoke chatgpt.tokens.use.direct",
      ]))
    let p = try await auth.exchange(id: "one", code: "local-code")
    precondition(p.granted && p.subject == "account1")
    TestTransport.stub(jwks, publicJWK)
    do {
      _ = try await Identity.verify(
        input + "." + Data(repeating: 0, count: 256).base64url, client: "one", nonce: auth.nonce)
      fatalError("Invalid signature accepted")
    } catch {}
    var p2 = Profile(
      id: "two", subject: "account2", label: "Second", access: randomKey(), refresh: "",
      identity: "", expires: Date().addingTimeInterval(600), granted: true)
    p2.model = "manual-choice"
    p2.effort = "medium"
    try a.change {
      $0.profiles = [p, p2]
      $0.activeID = p.id
    }
    let rotated = randomKey()
    TestTransport.stub(
      tokens, try json(["access_token": randomKey(), "refresh_token": rotated, "expires_in": 3600]))
    async let c1 = a.credential()
    async let c2 = a.credential()
    let pair = try await (c1, c2)
    precondition(
      pair.0.access == pair.1.access && pair.0.refresh == rotated
        && TestTransport.count(tokens) == 2)
    let listing = try json([
      "models": [
        ["slug": p.model, "visibility": "list"], ["slug": p2.model, "visibility": "list"],
      ]
    ])
    TestTransport.stub(catalog, listing)
    await a.catalog()
    precondition(a.canTranslate && a.selection?.id == p.model)
    let text = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"测试\"}\n\n"
    let end = "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n"
    let t = try Translation(["from": "en", "to": "zh-Hans", "text": "Public sample"])
    TestTransport.stub(responses, Data((text + end).utf8))
    var shown = ""
    let output = try await a.run(t) { shown += $0 }
    precondition(shown == "测试" && shown == output && !a.lastTime.isEmpty)
    TestTransport.stub(responses, Data(text.utf8))
    do {
      _ = try await a.run(t) { _ in }
      fatalError("Interrupted request accepted")
    } catch {}
    TestTransport.offline(responses)
    do {
      _ = try await a.run(t) { _ in }
      fatalError("Offline request accepted")
    } catch { precondition(message(error).contains("网络")) }
    TestTransport.stub(
      responses,
      Data(
        (text
          + "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n")
          .utf8))
    do {
      _ = try await a.run(t) { _ in }
      fatalError("Limit ignored")
    } catch { a.report(error) }
    precondition(!a.canTranslate && TestTransport.count(responses) == 4)
    TestTransport.stub(catalog, listing)
    a.select(p2.id)
    for _ in 0..<100 {
      if a.canTranslate { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(
      a.canTranslate && a.selection?.id == p2.model && a.current?.effort == "medium"
        && a.lastTime.isEmpty)
    TestTransport.stub(catalog, listing)
    a.select(p.id)
    for _ in 0..<100 {
      if a.canTranslate { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(a.current?.effort == "low" && a.canTranslate)
    TestTransport.stub(revoked, Data(), 503)
    TestTransport.stub(revoked, Data())
    await a.logout()
    precondition(
      !a.canTranslate && a.current?.refresh == "" && a.current?.identity == ""
        && a.current?.access == "" && TestTransport.count(revoked) == 2)
    precondition(a.secrets.profiles.last?.access == p2.access)
  }
}
