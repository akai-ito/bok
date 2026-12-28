import Foundation

public struct ChatChoice: Codable, Equatable, Sendable {
  public let provider: String
  public let model, effort: String?

  public init(provider: String, model: String? = nil, effort: String? = nil) {
    self.provider = provider
    self.model = model
    self.effort = effort
  }

  public func apply<Source>(to book: inout DraftBook<Source>) {
    book.provider = provider
    book.model = model
    book.effort = effort
  }
}

/// Store only the model selection. Text, files and temporary chats stay outside preferences.
public struct ChatChoices {
  private let defaults: UserDefaults
  private let prefix = "bok.chatChoice."
  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public subscript(thread: String?) -> ChatChoice? {
    get {
      guard let data = defaults.data(forKey: prefix + (thread ?? "new")) else { return nil }
      return try? JSONDecoder().decode(ChatChoice.self, from: data)
    }
    nonmutating set {
      let key = prefix + (thread ?? "new")
      if let newValue { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
      else { defaults.removeObject(forKey: key) }
    }
  }

  public func clear() {
    for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
      defaults.removeObject(forKey: key)
    }
  }
}
