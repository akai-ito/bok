import Foundation
import ParallaxLogic
import Security

struct ReplyFile: Decodable, Identifiable, Sendable {
  let id, name: String
  let bytes: Int64
}

struct Event: Decodable, Sendable {
  let type, status, attachmentTitle, detail, outcome, notice: String?
  let voiceInput: String?
  let command: String?
  let matches: [Item]?
  let update, failed: Bool?
  let label, ref, state, model, draft: String?
  var text: String?
  let canvas: LiveAnswer?
  let tools: [Event]?
  let steers: [SteerMessage]?
  let files: [ReplyFile]?
  let uploads: [ReplyFile]?
  let action, pattern: String?
  let queries: [String]?
  let citations, links: [WebLink]?
  let elapsed: Double?
}
struct StoredTurn: Decodable, Sendable {
  let id, question, answer: String
  let date: String?
  let result: Event
}
struct DiscoveryUpdate: Decodable, Sendable {
  let date, title, body, link: String
  let sources: [WebLink]
}

struct Item: Decodable, Identifiable, Sendable {
  struct Meta: Decodable, Sendable {
    struct Field: Decodable, Sendable { let field, value: String }
    var fields: [Field]?
    var discovery: DiscoveryDetails?
    var updates: [DiscoveryUpdate]?
    var priority: Int?
    var mailBlocks: [MailBlock]?
    var hasHTML: Bool?
    var to, cc: [String]?
    var speaker, quote, sender, chat, participant, contact_name: String?
    var sender_phone, conversation_phone, conversation_username: String?
    var group, self_chat: Bool?
    struct Media: Decodable, Sendable {
      let name, mime, status: String?
    }
    var media: Media?
    var end, origin, linked, address, name, recipient, messageID, uid: String?
    var change, reason: String?
    var hook, link, why, state, topic, publisher, match, from: String?
    var people: [String]?
    var location, notes, status, category, reading: String?
    var restricted, complete, loved: Bool?
    var provider, folder, movedTo: String?
    var seen, flagged, outgoing, blocked, unsubscribeRequested, truncated, isDraft: Bool?
  }
  let id, kind, title, body, date, source: String
  var meta: Meta?
}
struct SearchPage: Decodable, Sendable {
  let items: [Item]
  let pending, errors: [String]
}
struct Status: Decodable {
  struct Source: Decodable {
    let source, status: String
    let last: String?
    let count: Int
  }
  let version: Int
  let studio: Bool
  let sources: [Source]
}
struct LostStream: Error {}
struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
struct Connection: Codable, Sendable, Equatable {
  var address: String
  var token: String

  private static let service = "parallax.personal.endpoint"
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: "owner",
    ]
  }
  static func current() throws -> Connection? {
    var q = query
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw Failure("Couldn’t read the saved connection from Keychain.")
    }
    do { return try JSONDecoder().decode(Self.self, from: data) } catch {
      throw Failure("The saved server connection is unreadable. Reconnect in Settings.")
    }
  }
  func save() throws {
    var attrs: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(self),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let status = SecItemUpdate(Self.query as CFDictionary, attrs as CFDictionary)
    if status == errSecSuccess { return }
    attrs.merge(Self.query) { a, _ in a }
    guard status == errSecItemNotFound, SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    else {
      throw Failure("Couldn’t save the connection in Keychain.")
    }
  }
  static func forget() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Failure("Couldn’t remove this connection from Keychain. The iPhone is still connected.")
    }
  }
  static let session = URLSession(configuration: .ephemeral)
  func request(
    _ path: String, _ method: String = "GET", _ body: Data? = nil, params: [String: String] = [:]
  ) throws -> URLRequest {
    guard var url = URLComponents(string: address), let host = url.host,
      url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)),
      url.user == nil, url.password == nil
    else { throw Failure("Enter an HTTPS server address.") }
    url.path = "/v1/" + path
    url.queryItems =
      params.isEmpty ? nil : params.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let endpoint = url.url, token.count >= 32 else {
      throw Failure("Check the address and access key.")
    }
    var request = URLRequest(url: endpoint, timeoutInterval: method == "GET" ? 90 : 1210)
    request.httpMethod = method
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    return request
  }
  func check(_ response: URLResponse) throws {
    guard let r = response as? HTTPURLResponse else { throw Failure("Unexpected server reply.") }
    switch r.statusCode {
    case 200...299: return
    case 401: throw Failure("The server didn’t accept that access key.")
    case 403: throw Failure("This source is for reading only.")
    case 404: throw Failure("This item is no longer available.")
    case 409 where r.url?.lastPathComponent == "workouts":
      throw Failure(
        "This session was already saved with different details. Check Health before trying again.")
    case 409: throw Failure("The request conflicts with an existing or unfinished change.")
    case 413 where r.url?.lastPathComponent == "reply":
      throw Failure("Choose up to 10 MiB of files. The full reply must fit in 30 MiB.")
    case 413: throw Failure("Choose smaller files. The limit is \(DraftFile.maxMiB) MiB per message.")
    case 422 where r.url?.pathComponents.contains("models") == true:
      throw Failure("This model setting is unavailable. Refresh the task and try again.")
    case 422: throw Failure("Check the selected files, source and length of your message.")
    case 502 where r.url?.lastPathComponent == "studio": throw Failure("Studio is unavailable.")
    case 502 where r.url?.pathComponents.contains("models") == true:
      throw Failure("The server couldn’t read the Codex account.")
    case 502 where r.url?.pathComponents.contains("discoveries") == true:
      throw Failure("Research couldn’t finish. Try again in a moment.")
    case 502: throw Failure("Bok’s server is temporarily unavailable. Try again in a moment.")
    default: throw Failure("Request failed (\(r.statusCode)).")
    }
  }
  func fetch<T: Decodable & Sendable>(
    _ path: String, params: [String: String] = [:], method: String = "GET", json: Data? = nil
  ) async throws -> T {
    let (data, response) = try await Self.session.data(
      for: request(path, method, json, params: params))
    try check(response)
    return try JSONDecoder().decode(T.self, from: data)
  }
  func save(_ reference: SavedReference) async throws -> Item {
    try await fetch("notes/saved", method: "POST", json: JSONEncoder().encode(reference))
  }

  func dismiss(_ item: Item) async throws {
    let (_, response) = try await Self.session.data(for: request("notes/" + item.id, "DELETE"))
    try check(response)
  }
  func stopGeneration(_ id: UUID) async throws {
    let (_, response) = try await Self.session.data(
      for: request("turns/\(id)/generation", "DELETE"))
    try check(response)
  }

  func steer(_ message: SteerMessage, turn: UUID) async throws -> [SteerMessage] {
    struct Receipt: Decodable { let steers: [SteerMessage] }
    let body = try JSONEncoder().encode(message)
    var request = try request("turns/\(turn)/steer", "POST", body)
    request.timeoutInterval = 30
    let (data, response) = try await Self.session.data(for: request)
    try check(response)
    let receipt = try JSONDecoder().decode(Receipt.self, from: data)
    guard receipt.steers.contains(where: { $0.id == message.id }) else {
      throw Failure("Couldn’t confirm steering.")
    }
    return receipt.steers
  }

  func stream(
    _ body: Data?, id: UUID, saved: Bool, files: [DraftFile] = [],
    reconnecting: @escaping @MainActor @Sendable (Bool) -> Void,
    receive: @escaping @MainActor @Sendable (Event) -> Void
  ) async throws {
    // Encode only when the user submits, off the main actor. Reconnects use a GET.
    var data = body
    if let body, !files.isEmpty {
      guard var request = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        throw Failure("Couldn’t prepare the attachments.")
      }
      request["uploads"] = files.map { ["name": $0.name, "data": $0.data.base64EncodedString()] }
      data = try JSONSerialization.data(withJSONObject: request, options: .withoutEscapingSlashes)
    }
    var cursor = 0
    var attempts = 0
    let pump = await ReplyPump(receive: receive)
    while true {
      try Task.checkCancellation()
      let resume = data == nil || attempts > 0
      var next =
        try resume
        ? request("turns/\(id)/stream", params: ["after": String(cursor)])
        : request("chat", "POST", data)
      next.timeoutInterval = 1210
      do {
        let (bytes, response) = try await Self.session.bytes(for: next)
        if resume, let http = response as? HTTPURLResponse {
          if http.statusCode == 404 {
            if !saved { throw Failure("Temporary answer is no longer available.") }
            throw Failure("The server didn’t receive this question.")
          }
          if http.statusCode == 409 { throw Failure("The reply was interrupted on the server.") }
        }
        try check(response)
        if resume { await reconnecting(false) }
        for try await line in bytes.lines {
          try Task.checkCancellation()
          if line.isEmpty { continue }
          let event: Event
          do {
            event = try JSONDecoder().decode(Event.self, from: Data(line.utf8))
          } catch DecodingError.dataCorrupted(_) where !line.hasSuffix("}") {
            // A socket can close halfway through a line. Never advance past an incomplete event.
            throw URLError(.networkConnectionLost)
          }
          cursor += 1
          if event.type == "delta" {
            await pump.add(event)
            continue
          }
          await pump.flush()
          if event.type == "error" { throw Failure(event.label ?? "Reply interrupted.") }
          await receive(event)
          if event.type == "done" || event.type == "snapshot" { return }
        }
        throw URLError(.networkConnectionLost)
      } catch let error as URLError {
        await pump.flush()
        try Task.checkCancellation()
        guard
          [
            .networkConnectionLost, .cancelled, .timedOut, .notConnectedToInternet,
            .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
          ].contains(error.code)
        else { throw error }
        guard attempts < 6 else {
          if !saved { throw Failure("Lost connection to this temporary answer.") }
          throw LostStream()
        }
        await reconnecting(true)
        attempts += 1
        try await Task.sleep(for: .milliseconds(min(4000, 300 << (attempts - 1))))
      }
    }
  }
}

// Paint the first fragment now. Coalesce fast bursts without ever holding the last
// word hostage until another network packet arrives.
@MainActor private final class ReplyPump {
  private var queued: Event?
  private var timer: Task<Void, Never>?
  private var last: ContinuousClock.Instant?
  private let receive: @MainActor @Sendable (Event) -> Void

  init(receive: @escaping @MainActor @Sendable (Event) -> Void) {
    self.receive = receive
  }
  func add(_ event: Event) {
    if queued == nil { queued = event } else { queued?.text?.append(event.text ?? "") }
    guard let last else {
      flush()
      return
    }
    let delay = Duration.milliseconds(32) - last.duration(to: .now)
    if delay <= .zero {
      flush()
      return
    }
    guard timer == nil else { return }
    timer = Task { [weak self] in
      try? await Task.sleep(for: delay)
      if !Task.isCancelled { self?.flush() }
    }
  }
  func flush() {
    timer?.cancel()
    timer = nil
    if let event = queued {
      queued = nil
      last = .now
      receive(event)
    }
  }
}
