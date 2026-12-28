import ImageIO
import ParallaxLogic
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct DraftFileStrip: View {
  @Environment(Session.self) private var session

  var body: some View {
    if !session.localFiles.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: Measure.gap) {
          ForEach(session.localFiles) { file in
            HStack(spacing: 0) {
              InputDocument(file: .local(file), compact: true)
              Button { session.removeFile(file) } label: {
                Image(systemName: "xmark.circle.fill").glyph(17)
                  .foregroundStyle(Ink.secondary).frame(width: Measure.hit, height: Measure.hit)
              }.accessibilityLabel("Remove " + file.name)
            }
            .background(Ink.quietControl, in: .rect(cornerRadius: 16))
          }
        }.padding(.horizontal, Measure.gap)
      }.scrollIndicators(.hidden).padding(.top, Measure.gap)
    }
  }
}

struct InputDocument: View {
  enum Source: Sendable {
    case local(DraftFile)
    case remote(ReplyFile)

    var name: String {
      switch self {
      case .local(let f): f.name
      case .remote(let f): f.name
      }
    }
    var size: Int64 {
      switch self {
      case .local(let f): Int64(f.data.count)
      case .remote(let f): f.bytes
      }
    }
    var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }
    var photo: Bool { type?.conforms(to: .image) == true }
    var symbol: String {
      if photo { return "photo" }
      if type == .pdf { return "doc.richtext" }
      return type == .commaSeparatedText ? "tablecells" : "doc.text"
    }

    func bytes(from connection: Connection?) async throws -> Data {
      switch self {
      case .local(let f): return f.data
      case .remote(let f):
        guard let connection, UUID(uuidString: f.id) != nil, f.bytes > 0,
          f.bytes <= DraftFile.maxBytes else { throw Failure("Check the attachment and connection.") }
        let (data, response) = try await Connection.session.data(
          for: connection.request("files/" + f.id))
        try connection.check(response)
        guard data.count == f.bytes else { throw Failure("The download was incomplete.") }
        return data
      }
    }

    @concurrent func thumbnail(_ connection: Connection?, compact: Bool) async throws -> UIImage {
      let data = try await bytes(from: connection)
      try Task.checkCancellation()
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: compact ? 176 : 720,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      guard let input = CGImageSourceCreateWithData(data as CFData, nil),
        let thumb = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary)
      else { throw Failure("Couldn’t show this photo.") }
      return UIImage(cgImage: thumb)
    }

    @concurrent func preparePreview(_ connection: Connection?) async throws -> URL {
      guard !["", ".", ".."].contains(name), URL(filePath: name).lastPathComponent == name else {
        throw Failure("Invalid attachment name.")
      }
      let data = try await bytes(from: connection)
      try Task.checkCancellation()
      let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let url = dir.appending(component: name)
      do {
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
      } catch {
        try? FileManager.default.removeItem(at: dir)
        throw error
      }
    }
  }

  let file: Source
  var compact = false
  @Environment(Session.self) private var session
  @State private var thumbnail: UIImage?
  @State private var preview: URL?
  @State private var issue: String?
  @State private var opening = false

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      Button {
        opening = true
      } label: {
        HStack(spacing: Measure.gap) {
          if file.photo, let thumbnail {
            if compact {
              Image(uiImage: thumbnail).resizable().scaledToFill()
                .frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 12))
            } else {
              let size = thumbnail.size
              let fit = min(240 / max(size.width, 1), 220 / max(size.height, 1))
              Image(uiImage: thumbnail).resizable()
                .frame(width: size.width * fit, height: size.height * fit)
                .clipShape(.rect(cornerRadius: 16))
            }
          } else {
            HStack(spacing: Measure.gap) {
              Image(systemName: file.symbol).glyph(23)
                .foregroundStyle(file.type == .pdf ? Ink.Figure.gold : Ink.Figure.blue)
              VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.name).font(TypeStyle.detail)
                  .lineLimit(2).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                  .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              }
            }.frame(maxWidth: compact ? 156 : 230, minHeight: 42, alignment: .leading)
              .padding(.leading, 10).padding(.trailing, compact ? 0 : 10)
          }
        }.padding(4)
          .background(compact ? Color.clear : Ink.message, in: .rect(cornerRadius: 18))
          .overlay { if opening { LoadingMark() } }
      }
      .buttonStyle(.plain).disabled(opening).accessibilityLabel("Preview " + file.name)
      if let issue { Text(issue).font(TypeStyle.caption).foregroundStyle(Ink.warning) }
    }
    .task {
      guard file.photo, thumbnail == nil else { return }
      let connection = session.connection
      do {
        let image = try await file.thumbnail(connection, compact: compact)
        if !Task.isCancelled, connection == session.connection { thumbnail = image }
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
    .task(id: opening) {
      guard opening else { return }
      defer { opening = false }
      let connection = session.connection
      do {
        let url = try await file.preparePreview(connection)
        guard !Task.isCancelled, session.connection == connection else { remove(url); return }
        issue = nil
        preview = url
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
    .quickLookPreview($preview)
    .onChange(of: preview) { old, new in
      if let old, old != new { remove(old) }
    }
  }

  private func remove(_ url: URL) {
    let dir = url.deletingLastPathComponent()
    guard UUID(uuidString: dir.lastPathComponent) != nil,
      dir.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
    else { return }
    try? FileManager.default.removeItem(at: dir)
  }
}
