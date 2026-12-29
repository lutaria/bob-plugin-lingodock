import Foundation
import Network

struct Problem: LocalizedError {
  let message: String
  init(_ text: String) { message = text }
  var errorDescription: String? { message }
}
func message(_ error: Error) -> String {
  if let problem = error as? Problem { return problem.message }
  if error is CancellationError || (error as? URLError)?.code == .cancelled { return "已取消。" }
  if let network = error as? URLError {
    return "网络连接失败（\(network.errorCode)），请检查网络及系统代理后重试。"
  }
  return "处理失败，请重试或在译桥中检查设置。"
}

typealias Object = [String: Any]
func json(_ obj: Object) throws -> Data { try JSONSerialization.data(withJSONObject: obj) }
func object(_ data: Data) throws -> Object {
  guard let o = try? JSONSerialization.jsonObject(with: data) as? Object else {
    throw Problem("数据格式不正确。")
  }
  return o
}
struct LocalRequest {
  let method: String
  let path: String
  let headers: [String: String]
  let body: Data

  static func parse(_ bytes: Data, port: UInt16, limit: Int) throws -> LocalRequest? {
    let invalid = Problem("无效的本机请求。")
    guard bytes.count <= limit + 16384 else { throw invalid }
    guard let split = bytes.range(of: Data("\r\n\r\n".utf8)) else {
      if bytes.count > 16384 { throw invalid }
      return nil
    }
    guard split.lowerBound <= 16384,
      let header = String(data: bytes[..<split.lowerBound], encoding: .utf8)
    else { throw invalid }
    let lines = header.components(separatedBy: "\r\n")
    let top = lines[0].components(separatedBy: " ")
    guard top.count == 3, top[1].hasPrefix("/"), top[2] == "HTTP/1.1" else { throw invalid }
    var fields = [String: String]()
    for line in lines.dropFirst() {
      guard let i = line.firstIndex(of: ":") else { throw invalid }
      let key = line[..<i].lowercased()
      guard fields[key] == nil else { throw invalid }
      fields[key] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    guard fields["host"] == "127.0.0.1:\(port)", fields["transfer-encoding"] == nil,
      let length = Int(fields["content-length"] ?? "0"), length >= 0, length <= limit
    else { throw invalid }
    let body = bytes.suffix(from: split.upperBound)
    if body.count < length { return nil }
    guard body.count == length else { throw invalid }
    return LocalRequest(method: top[0], path: top[1], headers: fields, body: Data(body))
  }
}

// One bounded HTTP/1.1 request per socket. Connection closes delimit streaming bodies.
@MainActor final class Peer {
  let connection: NWConnection
  let port: UInt16
  var onClose: (() -> Void)?
  private var data = Data()
  private var finished = false, received = false
  private var timeout: Task<Void, Never>?
  var job: Task<Void, Never>?
  init(_ c: NWConnection, port: UInt16) {
    connection = c
    self.port = port
  }
  func start(_ handler: @escaping @MainActor (LocalRequest, Peer) -> Void) {
    connection.stateUpdateHandler = { [weak self] state in
      Task { @MainActor in
        switch state {
        case .failed, .cancelled: self?.close()
        default: break
        }
      }
    }
    connection.start(queue: .main)
    timeout = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 10_000_000_000)
      if let self, !self.received { self.close() }
    }
    read(handler)
  }
  private func read(_ handler: @escaping @MainActor (LocalRequest, Peer) -> Void) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self] piece, _, end, error in
      Task { @MainActor in
        guard let self, !self.finished else { return }
        if let piece { self.data.append(piece) }
        do {
          if let req = try LocalRequest.parse(self.data, port: self.port, limit: 256000) {
            self.received = true
            self.data = Data()
            handler(req, self)
            if !self.finished {
              self.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) {
                [weak self] _, _, _, _ in
                Task { @MainActor in if self?.finished == false { self?.close() } }
              }
            }
          } else if end || error != nil {
            self.close()
          } else {
            self.read(handler)
          }
        } catch { self.deny() }
      }
    }
  }
  func close() {
    timeout?.cancel()
    job?.cancel()
    job = nil
    finished = true
    connection.cancel()
    onClose?()
    onClose = nil
  }
  private func send(_ bytes: Data, end: Bool = false) {
    guard !finished else { return }
    finished = end
    connection.send(
      content: bytes,
      completion: .contentProcessed { [weak self] err in
        if end || err != nil { Task { @MainActor in self?.close() } }
      })
  }
  func header(_ type: String, status: String = "200 OK") {
    send(
      Data(
        "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'\r\nConnection: close\r\n\r\n"
          .utf8))
  }
  func event(_ obj: Object, end: Bool = false) {
    var line = (try? json(obj)) ?? Data("{}".utf8)
    // Bob may decode each network chunk separately. Keep each byte valid ASCII,
    // including when a transport boundary falls in the middle of a character.
    if !line.allSatisfy({ $0 < 128 }) {
      var ascii = Data()
      for unit in String(decoding: line, as: UTF8.self).utf16 {
        if unit < 128 {
          ascii.append(UInt8(unit))
        } else {
          ascii.append(contentsOf: String(format: "\\u%04x", unit).utf8)
        }
      }
      line = ascii
    }
    line.append(10)
    send(line, end: end)
  }
  func reply(_ obj: Object) {
    header("application/json; charset=utf-8")
    event(obj, end: true)
  }
  func page(_ text: String) {
    header("text/plain; charset=utf-8")
    send(Data(text.utf8), end: true)
  }
  func deny() {
    header("application/json", status: "403 Forbidden")
    event(["error": "拒绝未授权的请求。"], end: true)
  }
}

@MainActor final class Loopback {
  private var listener: NWListener?
  private var peers = [UUID: Peer]()
  var port: UInt16 { listener?.port?.rawValue ?? 0 }
  func stop() {
    listener?.cancel()
    listener = nil
    for peer in Array(peers.values) { peer.close() }
  }
  func listen(
    port: UInt16 = 0, ready: @escaping @MainActor (Result<UInt16, Error>) -> Void,
    handler: @escaping @MainActor (LocalRequest, Peer) -> Void
  ) {
    stop()
    do {
      let tcp = NWProtocolTCP.Options()
      tcp.noDelay = true
      let params = NWParameters(tls: nil, tcp: tcp)
      params.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
      params.allowLocalEndpointReuse = true
      let l = try NWListener(using: params)
      listener = l
      l.stateUpdateHandler = { [weak self, weak l] state in
        Task { @MainActor in
          guard let self, let l, self.listener === l else { return }
          switch state {
          case .ready: if let p = l.port { ready(.success(p.rawValue)) }
          case .failed: ready(.failure(Problem("无法启动本机监听，请检查端口是否被占用。")))
          default: break
          }
        }
      }
      l.newConnectionHandler = { [weak self, weak l] c in
        Task { @MainActor in
          guard let self, let l, self.listener === l, self.peers.count < 24,
            case .hostPort(let host, _) = c.endpoint, case .ipv4(let ip) = host,
            ip.rawValue == IPv4Address.loopback.rawValue
          else {
            c.cancel()
            return
          }
          let id = UUID()
          let peer = Peer(c, port: self.port)
          self.peers[id] = peer
          peer.onClose = { [weak self] in self?.peers[id] = nil }
          peer.start(handler)
        }
      }
      l.start(queue: .main)
    } catch { ready(.failure(Problem("本机服务启动失败。"))) }
  }
}
