import CryptoKit
import Foundation
import Security

extension Data {
  var base64url: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
  init?(url64: String) {
    let s = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    self.init(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4))
  }
}
func randomKey() -> String {
  SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64url }
}
func encodeForm(_ parameters: [String: String]) -> String {
  var c = CharacterSet.alphanumerics
  c.insert(charactersIn: "-._~")
  func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: c) ?? "" }
  return parameters.sorted { $0.key < $1.key }.map { "\(esc($0.key))=\(esc($0.value))" }.joined(
    separator: "&")
}

struct Profile: Codable {
  let id: String, subject: String
  var label: String, access: String, refresh: String, identity: String, expires: Date, granted: Bool
  var model: String = "gpt-6.3-astra", effort: String = "low"
  var signedIn: Bool { !access.isEmpty }
}
struct Secrets: Codable {
  var host = "urn:uuid:" + UUID().uuidString.lowercased()
  var profiles = [Profile](), activeID = "", pendingID = ""
  var pairKey = "", bootstrap = "", deadline = Date.distantPast
  var active: Profile? { profiles.first { $0.id == activeID } }
}
struct Vault {
  private let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.lingodock.bob.helper", kSecAttrAccount as String: "session-v1",
    kSecAttrSynchronizable as String: false,
  ]
  func load() throws -> Secrets {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return Secrets() }
    guard status == errSecSuccess, let data = item as? Data,
      let value = try? JSONDecoder().decode(Secrets.self, from: data)
    else { throw Problem("无法读取钥匙串，请解锁钥匙串并重新打开译桥。") }
    return value
  }
  func save(_ state: Secrets) throws {
    let data = try JSONEncoder().encode(state)
    var change = [kSecValueData as String: data as Any]
    var status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
    if status == errSecItemNotFound {
      change.merge(query) { a, _ in a }
      change[kSecAttrLabel as String] = "LingoDock · 译桥"
      change[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      status = SecItemAdd(change as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("无法保存到 macOS 钥匙串。") }
  }
  func clear() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Problem("无法清除钥匙串，请重试。")
    }
  }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
enum Cloud {
  static let issuer = "https://auth.openai.com"
  static let api = "https://api.openai.com/v1"
  static let resource = api
  static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    #if TESTING
      c.protocolClasses = [TestTransport.self]
    #endif
    c.httpCookieStorage = nil
    c.urlCache = nil
    c.urlCredentialStorage = nil
    c.timeoutIntervalForRequest = 35
    c.timeoutIntervalForResource = 90
    c.httpShouldSetCookies = false
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
  }()
  static func form(_ endpoint: String, _ fields: [String: String]) -> URLRequest {
    var req = URLRequest(url: URL(string: issuer + "/api/accounts/oauth/" + endpoint)!)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = Data(encodeForm(fields).utf8)
    return req
  }
  static func apiRequest(_ path: String, access: String) -> URLRequest {
    var req = URLRequest(url: URL(string: api + path)!)
    req.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
    return req
  }
  static func read(_ req: URLRequest) async throws -> Object {
    let (data, response) = try await session.data(for: req)
    let result = (try? object(data)) ?? [:]
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else { throw responseError(code, result) }
    return result
  }
  static func responseError(_ status: Int, _ data: Object) -> Problem {
    let e = (data["error"] as? Object) ?? data
    let code = e["code"] as? String ?? data["error"] as? String ?? ""
    switch code {
    case "subscription_sharing_user_not_eligible": return Problem("当前账号或工作区未获准共享订阅，请检查权限。")
    case "subscription_sharing_usage_limit_exceeded": return Problem("已达到应用或订阅的用量限制，请在译桥中查看用量。")
    case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
      return Problem("暂时无法确认账号或额度，登录信息已保留，请稍后重试。")
    case "subscription_sharing_unsupported_capability": return Problem("当前模型或推理强度不支持本次请求，请更改配置。")
    case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
      return Problem("本次授权范围不足，请检查订阅授权。")
    case "subscription_sharing_invalid_user": return Problem("无法验证订阅账号，请检查登录和工作区。")
    case "subscription_sharing_route_not_supported": return Problem("订阅暂不支持此请求，请检查译桥更新。")
    case "invalid_grant", "invalid_token", "token_expired": return Problem("登录已失效，请在译桥中重新授权。")
    case "model_not_found", "unsupported_value", "unsupported_parameter":
      return Problem("当前配置不可用，请在译桥中改选模型或推理强度。")
    default: break
    }
    switch status {
    case 400: return Problem("请求未被接受，请检查授权、模型及推理强度。")
    case 401: return Problem("登录凭据或订阅授权失效，请在译桥中重新登录。")
    case 403: return Problem("当前账号、工作区或地区未获准使用此服务。")
    case 429: return Problem("用量受限或请求太频繁，请查看 ChatGPT 用量并稍后重试。")
    case 500...599: return Problem("OpenAI 服务暂时不可用（\(status)），请稍后重试。")
    default: return Problem("OpenAI 未能完成请求（\(status)）。")
    }
  }
}

// The public issuer publishes RSA keys as JWK. Security.framework performs signature verification.
enum Identity {
  static let invalid = Problem("身份验证失败，未保存本次凭据。请重新登录。")
  private static func der(_ tag: UInt8, _ value: Data) -> Data {
    var length = value.count
    var bytes = [UInt8]()
    repeat {
      bytes.insert(UInt8(length & 255), at: 0)
      length >>= 8
    } while length > 0
    if value.count >= 128 { bytes.insert(0x80 | UInt8(bytes.count), at: 0) }
    return Data([tag] + bytes) + value
  }
  static func publicKey(_ jwk: Object) throws -> SecKey {
    func number(_ name: String) throws -> Data {
      guard let s = jwk[name] as? String, var data = Data(url64: s), let first = data.first else {
        throw invalid
      }
      if first >= 128 { data.insert(0, at: 0) }
      return der(2, data)
    }
    let data = try der(0x30, number("n") + number("e"))
    let attrs =
      [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
      as CFDictionary
    guard let key = SecKeyCreateWithData(data as CFData, attrs, nil) else { throw invalid }
    return key
  }
  static func verify(_ token: String, client: String, nonce: String) async throws -> (
    String, String
  ) {
    let parts = token.components(separatedBy: ".")
    guard parts.count == 3, let h = Data(url64: parts[0]), let payload = Data(url64: parts[1]),
      let sig = Data(url64: parts[2])
    else { throw invalid }
    let head = try object(h)
    guard head["alg"] as? String == "RS256", let kid = head["kid"] as? String else { throw invalid }
    let jwks = try await Cloud.read(
      URLRequest(url: URL(string: Cloud.issuer + "/.well-known/jwks.json")!))
    guard
      let jwk = (jwks["keys"] as? [Object])?.first(where: {
        $0["kid"] as? String == kid && $0["kty"] as? String == "RSA"
          && ($0["use"] as? String ?? "sig") == "sig"
          && ($0["alg"] as? String ?? "RS256") == "RS256"
      })
    else { throw invalid }
    let key = try publicKey(jwk)
    guard SecKeyGetBlockSize(key) >= 256,
      SecKeyVerifySignature(
        key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData,
        sig as CFData, nil)
    else { throw invalid }
    return try claims(object(payload), client: client, nonce: nonce)
  }
  static func claims(_ c: Object, client: String, nonce: String) throws -> (String, String) {
    let aud = c["aud"] as? [String] ?? [c["aud"] as? String ?? ""]
    guard c["iss"] as? String == Cloud.issuer, !client.isEmpty, aud.contains(client),
      aud.count == 1 || c["azp"] as? String == client,
      c["azp"] == nil || c["azp"] as? String == client,
      !nonce.isEmpty, c["nonce"] as? String == nonce, let expires = c["exp"] as? Double,
      expires > Date().timeIntervalSince1970,
      let subject = c["sub"] as? String, !subject.isEmpty
    else { throw invalid }
    return (subject, c["email"] as? String ?? "ChatGPT")
  }
}
struct Authorization {
  let verifier = randomKey(), state = randomKey(), nonce = randomKey()
  let client: String, redirect: String, host: String
  var forceConsent = false
  func loginURL() -> URL {
    var p = [
      "client_id": client.isEmpty ? "dynamic_agent_client" : client,
      "ext_agent_host_id": host, "state": state, "redirect_uri": redirect,
      "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
      "resource": Cloud.resource, "response_type": "code", "nonce": nonce,
      "code_challenge_method": "S256",
      "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64url,
    ]
    if client.isEmpty { p["agent_name_hint"] = "LingoDock" }
    if forceConsent { p["prompt"] = "consent" }
    return URL(string: Cloud.issuer + "/api/accounts/authorize?" + encodeForm(p))!
  }
  func extract(_ path: String) throws -> (String, String) {
    guard let url = URLComponents(string: path), url.path == "/auth/callback",
      let fields = url.queryItems
    else { throw Identity.invalid }
    func get(_ key: String) -> String? {
      let a = fields.filter { $0.name == key }
      return a.count == 1 ? a[0].value : nil
    }
    guard get("state") == state, fields.filter({ $0.name == "client_id" }).count <= 1 else {
      throw Identity.invalid
    }
    if fields.contains(where: { $0.name == "error" }) { throw Problem("本次授权未完成。可随时重新发起登录。") }
    let issued = get("client_id") ?? client
    guard !issued.isEmpty, issued != "dynamic_agent_client", client.isEmpty || client == issued,
      let code = get("code"), !code.isEmpty
    else { throw Identity.invalid }
    return (issued, code)
  }
  func exchange(id: String, code: String) async throws -> Profile {
    let t = try await Cloud.read(
      Cloud.form(
        "token",
        [
          "grant_type": "authorization_code", "client_id": id, "code": code,
          "code_verifier": verifier, "redirect_uri": redirect, "resource": Cloud.resource,
        ]))
    guard let jwt = t["id_token"] as? String, let access = t["access_token"] as? String,
      !access.isEmpty
    else { throw Identity.invalid }
    let (subject, label) = try await Identity.verify(jwt, client: id, nonce: nonce)
    let scope = (t["scope"] as? String ?? "").split(separator: " ")
    return Profile(
      id: id, subject: subject, label: label, access: access,
      refresh: t["refresh_token"] as? String ?? "", identity: jwt,
      expires: Date().addingTimeInterval(t["expires_in"] as? Double ?? 3600),
      granted: scope.contains("chatgpt.tokens.use.direct"))
  }
}
