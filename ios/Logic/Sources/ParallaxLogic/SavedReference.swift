import Foundation

/// The server resolves the original content, privacy rules and duplicate saves.
public enum SavedReference: Encodable, Sendable {
  case quote(String)
  case turn(UUID)

  public func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .quote(let id): try value.encode(["quote_id": id])
    case .turn(let id): try value.encode(["turn_id": id.uuidString.lowercased()])
    }
  }
}
