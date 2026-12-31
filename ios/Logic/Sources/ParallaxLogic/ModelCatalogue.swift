import Foundation

public struct ModelCatalogue: Decodable, Sendable {
  public struct Choice: Decodable, Identifiable, Sendable {
    public let id, name, standard: String
    public let efforts: [String]
  }

  public let models: [Choice]
  public let tasks: [ModelTask]
  public let codexDefault: String

  enum CodingKeys: String, CodingKey {
    case models, tasks
    case codexDefault = "codex_default"
  }

  /// A per-chat switch away from Studio should use the hosted model.
  public func codexModel(for taskID: String) -> String {
    let selected = task(taskID)?.effective
    return selected?.provider == "codex" ? selected?.model ?? codexDefault : codexDefault
  }

  public func lookup(_ id: String?) -> Choice? { models.first { $0.id == id } }
  public func task(_ id: String) -> ModelTask? { tasks.first { $0.id == id } }
}

public struct ModelTask: Decodable, Identifiable, Sendable {
  public let task, title, description: String
  public let providers, fields: [String]
  public let defaults, overrides, effective: Values
  public let sources: [String: String]
  public var id: String { task }

  public struct Values: Decodable, Equatable, Sendable {
    public let provider, model, reasoning: String?
    public let webSearch, shell: Bool?
    public let timeoutSeconds, maxAttempts: Int?

    enum CodingKeys: String, CodingKey {
      case provider, model, reasoning, shell
      case webSearch = "web_search"
      case timeoutSeconds = "timeout_seconds"
      case maxAttempts = "max_attempts"
    }

    public var customized: Bool {
      provider != nil || model != nil || reasoning != nil || webSearch != nil || shell != nil
        || timeoutSeconds != nil || maxAttempts != nil
    }
  }

  /// A different provider or model starts with its own reasoning level.
  public func reasoning(provider: String, model: String?, standard: String) -> String {
    guard provider == effective.provider, model == nil || model == overrides.model else {
      return standard
    }
    return effective.reasoning ?? standard
  }
}

/// Only one key changes at a time. A JSON null removes its override.
public enum ModelChange: Encodable, Sendable {
  case provider(String?), model(String?), reasoning(String?)
  case webSearch(Bool?), shell(Bool?)
  case timeoutSeconds(Int?), maxAttempts(Int?)

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: ModelTask.Values.CodingKeys.self)
    switch self {
    case .provider(let value): try values.encode(value, forKey: .provider)
    case .model(let value): try values.encode(value, forKey: .model)
    case .reasoning(let value): try values.encode(value, forKey: .reasoning)
    case .webSearch(let value): try values.encode(value, forKey: .webSearch)
    case .shell(let value): try values.encode(value, forKey: .shell)
    case .timeoutSeconds(let value): try values.encode(value, forKey: .timeoutSeconds)
    case .maxAttempts(let value): try values.encode(value, forKey: .maxAttempts)
    }
  }
}
