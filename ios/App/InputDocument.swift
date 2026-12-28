import ImageIO
import ParallaxLogic
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct DraftFileStrip: View {
  @Environment(Session.self) private var session

  var body: some View {
    if !session.localFiles.isEmpty {
      let photos = session.localFiles.map(InputDocument.Source.local).filter(\.photo)
      ScrollView(.horizontal) {
        HStack(spacing: Measure.gap) {
          ForEach(session.localFiles) { file in
            let source = InputDocument.Source.local(file)
            if source.photo {
              InputDocument(file: source, group: photos, tile: CGSize(width: 86, height: 86))
                .padding([.top, .trailing], Measure.tight)
                .overlay(alignment: .topTrailing) { remove(file, alignment: .topTrailing) }
            } else {
              HStack(spacing: 0) {
                InputDocument(file: source, compact: true)
                remove(file)
              }
              .background(Ink.quietControl, in: .rect(cornerRadius: 16))
            }
          }
        }.padding(.horizontal, Measure.gap)
      }.scrollIndicators(.hidden).padding(.top, Measure.gap)
    }
  }

  private func remove(_ file: DraftFile, alignment: Alignment = .center) -> some View {
    Button { session.removeFile(file) } label: {
      Image(systemName: "xmark.circle.fill").glyph(21)
        .foregroundStyle(Ink.primary, Ink.canvas)
        .frame(width: Measure.hit, height: Measure.hit, alignment: alignment)
        .contentShape(Rectangle())
    }.accessibilityLabel("Remove " + file.name)
  }
}

struct SentDocuments: View {
  let files: [InputDocument.Source]

  var body: some View {
    let photos = files.filter(\.photo)
    if photos.count > 1 {
      let columns = photos.count == 2 || photos.count == 4 ? 2 : 3
      let size = CGSize(width: columns == 2 ? 110 : 78, height: photos.count <= 3 ? 118 : 86)
      VStack(alignment: .trailing, spacing: Measure.tight) {
        ForEach(0..<((photos.count + columns - 1) / columns), id: \.self) { row in
          HStack(alignment: .top, spacing: Measure.tight) {
            // Sent slots are immutable even when the server assigns new IDs at completion.
            let start = row * columns
            ForEach(start..<min(start + columns, photos.count), id: \.self) { index in
              InputDocument(file: photos[index], group: photos, tile: size)
            }
          }
        }
      }
    } else if let photo = photos.first {
      InputDocument(file: photo)
    }
    ForEach(files.filter { !$0.photo }) { file in
      InputDocument(file: file)
    }
  }
}

// Keep the entire protected batch alive across swipes. Release it on dismissal,
// cancellation, a failed download, or removal of the presenting view.
private final class PreviewFiles {
  var urls = [URL]()
  deinit {
    for url in urls {
      let dir = url.deletingLastPathComponent()
      guard UUID(uuidString: dir.lastPathComponent) != nil,
        dir.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
      else { continue }
      try? FileManager.default.removeItem(at: dir)
    }
  }
}

struct InputDocument: View {
  struct Selection {
    let file: Source
    let group: [Source]
  }

  enum Source: Sendable, Identifiable {
    case local(DraftFile)
    case remote(ReplyFile)

    var id: String {
      switch self {
      case .local(let f): f.id.uuidString
      case .remote(let f): f.id
      }
    }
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

    @concurrent func thumbnail(_ connection: Connection?, tile: Bool) async throws -> UIImage {
      let data = try await bytes(from: connection)
      try Task.checkCancellation()
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: tile ? 500 : 720,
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
  var group: [Source] = []
  var tile: CGSize?
  var compact = false
  @Environment(Session.self) private var session
  @State private var thumbnail: UIImage?
  @State private var preview: URL?
  @State private var batch: PreviewFiles?
  @State private var issue: String?
  @State private var opening = false

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      Button {
        opening = true
      } label: {
        HStack(spacing: Measure.gap) {
          if let tile {
            ZStack {
              Ink.message
              if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
              } else if issue != nil {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.warning)
              } else if !opening { LoadingMark() }
            }
            .frame(width: tile.width, height: tile.height)
            .clipShape(.rect(cornerRadius: Measure.artRadius))
            .overlay {
              RoundedRectangle(cornerRadius: Measure.artRadius).strokeBorder(Ink.border, lineWidth: Measure.rule)
            }
            .contentShape(.rect(cornerRadius: Measure.artRadius))
          } else if file.photo, let thumbnail {
            let size = thumbnail.size
            let fit = min(240 / max(size.width, 1), 220 / max(size.height, 1))
            Image(uiImage: thumbnail).resizable()
              .frame(width: size.width * fit, height: size.height * fit)
              .clipShape(.rect(cornerRadius: 16))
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
        }.padding(tile == nil ? Measure.tight : 0)
          .background(compact || tile != nil ? Color.clear : Ink.message, in: .rect(cornerRadius: 18))
          .overlay { if opening { LoadingMark() } }
      }
      .buttonStyle(.plain).disabled(opening).accessibilityLabel("Preview " + file.name)
      if let issue {
        Text(issue).font(TypeStyle.caption).foregroundStyle(Ink.warning).frame(maxWidth: tile?.width)
      }
    }
    .task(id: file.id) {
      guard file.photo, thumbnail == nil else { return }
      let connection = session.connection
      do {
        let image = try await file.thumbnail(connection, tile: tile != nil)
        if !Task.isCancelled, connection == session.connection { thumbnail = image }
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
    .task(id: opening) {
      guard opening else { return }
      defer { opening = false }
      let connection = session.connection
      do {
        let files = group.isEmpty ? [file] : group
        guard let index = files.firstIndex(where: { $0.id == file.id }) else { return }
        let prepared = PreviewFiles()
        for source in files {
          let url = try await source.preparePreview(connection)
          prepared.urls.append(url)
          guard !Task.isCancelled, session.connection == connection else { return }
        }
        issue = nil
        batch = prepared
        preview = prepared.urls[index]
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
    .quickLookPreview($preview, in: batch?.urls ?? [])
    .onChange(of: preview) { _, new in if new == nil { batch = nil } }
  }
}
