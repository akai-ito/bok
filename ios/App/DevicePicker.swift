import AVFoundation
import CoreTransferable
import ImageIO
import ParallaxLogic
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedFile: Sendable {
  let name: String
  let data: Data
}

struct DevicePicker: View {
  let remaining: Int
  let bytesLeft: Int
  let picked: ([PickedFile]) -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var photos = [PhotosPickerItem]()
  @State private var filesOpen = false
  @State private var cameraOpen = false
  @State private var captured: UIImage?
  @State private var work: Task<Void, Never>?
  @State private var issue: String?
  private var slots: Int { min(remaining, DraftFile.maxCount) }
  private var full: Bool { slots <= 0 || bytesLeft <= 0 }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: Measure.gap))
        : AnyLayout(HStackLayout(spacing: Measure.gap))
      layout {
        PhotosPicker(
          selection: $photos, maxSelectionCount: max(1, slots),
          selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current
        ) {
          LibraryCard(title: "Photos", symbol: "photo", colour: Ink.Figure.blue)
        }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
          Button(action: openCamera) {
            LibraryCard(title: "Camera", symbol: "camera", colour: Ink.Figure.gold)
          }
        }
        Button { filesOpen = true } label: {
          LibraryCard(title: "Files", symbol: "folder", colour: Ink.Data.strength)
        }
      }
      .buttonStyle(.plain).disabled(full || work != nil)
      if work != nil {
        WorkingLabel(title: "Preparing attachments")
      } else if let issue {
        Text(verbatim: issue).foregroundStyle(Ink.warning).font(TypeStyle.detail)
      } else if full {
        Text("Remove an attachment to add another.").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      } else {
        Text("Up to \(DraftFile.maxCount) files · \(DraftFile.maxMiB) MiB total")
          .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
    }
    .onChange(of: photos) { _, selection in
      guard !selection.isEmpty else { return }
      photos.removeAll()
      prepare(.photos(selection))
    }
    .fileImporter(
      isPresented: $filesOpen, allowedContentTypes: AttachmentInput.types, allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls): if !urls.isEmpty { prepare(.files(urls)) }
      case .failure(let error): issue = error.localizedDescription
      }
    }
    .fullScreenCover(isPresented: $cameraOpen, onDismiss: {
      if let image = captured {
        captured = nil
        prepare(.camera(image))
      }
    }) {
      CapturePhoto { image in
        captured = image
        cameraOpen = false
      }.ignoresSafeArea()
    }
    .onDisappear { work?.cancel(); work = nil }
  }

  private func openCamera() {
    issue = nil
    work = Task {
      let allowed = await AVCaptureDevice.requestAccess(for: .video)
      guard !Task.isCancelled else { return }
      work = nil
      if allowed {
        cameraOpen = true
      } else {
        issue = "Allow camera access for Bok in Settings to take a photo."
      }
    }
  }

  private func prepare(_ selection: AttachmentInput) {
    guard work == nil else { return }
    issue = nil
    work = Task {
      do {
        let batch = try await selection.read(slots: slots, budget: min(bytesLeft, DraftFile.maxBytes))
        guard !Task.isCancelled else { return }
        work = nil
        picked(batch)
      } catch {
        guard !Task.isCancelled else { return }
        work = nil
        issue = error.localizedDescription
      }
    }
  }
}

private enum AttachmentInput: Sendable {
  case photos([PhotosPickerItem])
  case files([URL])
  case camera(UIImage)

  static let types: [UTType] = [.image, .pdf, .plainText, .commaSeparatedText, .json]
    + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }

  private var count: Int {
    switch self {
    case .photos(let items): items.count
    case .files(let urls): urls.count
    case .camera: 1
    }
  }

  // Read serially and publish the whole batch once. A provider failure or a
  // size error must not leave a surprising partial set in the composer.
  @concurrent func read(slots: Int, budget: Int) async throws -> [PickedFile] {
    guard count <= slots else {
      throw Failure("Choose \(max(0, slots)) or fewer files. A question can include up to \(DraftFile.maxCount).")
    }
    var batch: [PickedFile] = []
    var left = budget
    for index in 0..<count {
      try Task.checkCancellation()
      let file: PickedFile
      switch self {
      case .photos(let items):
        guard let transfer = try await items[index].loadTransferable(type: SelectedPhoto.self) else {
          throw Failure("Couldn’t read photo \(index + 1). Check that it has downloaded in Photos.")
        }
        file = transfer.file
      case .files(let urls):
        file = try Self.readFile(urls[index], available: left)
      case .camera(let image):
        file = try Self.render(image, title: "Camera")
      }
      guard file.name.utf8.count <= 240, !file.name.hasPrefix("."), !file.name.contains("\\"),
        !file.name.unicodeScalars.contains(where: {
          [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        })
      else { throw Failure("Choose a shorter filename without special characters.") }
      guard !file.data.isEmpty else { throw Failure("“\(file.name)” is empty.") }
      guard file.data.count <= left else { throw Self.tooLarge(file.name, remaining: left) }
      left -= file.data.count
      batch.append(file)
    }
    return batch
  }

  private static func tooLarge(_ name: String, remaining: Int) -> Failure {
    let space = ByteCountFormatter.string(fromByteCount: Int64(remaining), countStyle: .binary)
    return Failure("“\(name)” won’t fit in the remaining \(space). Choose fewer or smaller files. The limit is \(DraftFile.maxMiB) MiB per message.")
  }

  private static func readFile(_ url: URL, available: Int) throws -> PickedFile {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let name = url.lastPathComponent
    var error: NSError?
    var file: Result<PickedFile, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { local in
      file = Result {
        let ext = url.pathExtension.lowercased()
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
          return try Self.photo(local, title: url.deletingPathExtension().lastPathComponent)
        }
        guard ["pdf", "txt", "md", "markdown", "csv", "json"].contains(ext) else {
          throw Failure("Choose a still image, PDF, TXT, Markdown, CSV or JSON file.")
        }
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        var data = Data()
        while let part = try handle.read(upToCount: min(65536, available + 1 - data.count)),
          !part.isEmpty
        {
          data.append(part)
          guard data.count <= available else { throw Self.tooLarge(name, remaining: available) }
        }
        if ext != "pdf", data.contains(0) || String(data: data, encoding: .utf8) == nil {
          throw Failure("Save “\(name)” as UTF-8 text before attaching it.")
        }
        let suffix = ext == "markdown" ? "md" : ext
        return PickedFile(name: url.deletingPathExtension().lastPathComponent + "." + suffix, data: data)
      }
    }
    if let error { throw Failure("Couldn’t open “\(name)”. \(error.localizedDescription)") }
    guard let file else { throw Failure("Couldn’t retrieve “\(name)” from Files.") }
    return try file.get()
  }

  // Match the inspector's resolution. Give each photo a fair share of a full batch.
  private static let longEdge = 2200
  private static let photoBudget = DraftFile.maxBytes / DraftFile.maxCount

  fileprivate static func photo(_ url: URL, title: String) throws -> PickedFile {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let type = CGImageSourceGetType(source) as String?, let format = UTType(type),
      format.conforms(to: .image)
    else { throw Failure("Couldn’t read this photo.") }
    guard CGImageSourceGetCount(source) == 1 else {
      throw Failure("Choose a still image. Animated and multi-page images aren’t supported.")
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: longEdge,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      throw Failure("Couldn’t decode this photo.")
    }
    // Encode only the oriented pixels. No original EXIF, GPS or thumbnail
    // dictionaries are transferred. Keep text screenshots lossless where practical.
    let clean = UIImage(cgImage: frame)
    let alpha = [.first, .last, .premultipliedFirst, .premultipliedLast].contains(frame.alphaInfo)
    if format == .png || alpha {
      guard let data = clean.pngData() else { throw Failure("Couldn’t prepare this image.") }
      if data.count <= photoBudget {
        return PickedFile(name: title + ".png", data: data)
      }
      if alpha { return try render(clean, title: title) }
    }
    return try jpeg(clean, title: title)
  }

  private static func render(_ image: UIImage, title: String) throws -> PickedFile {
    let factor = min(1, CGFloat(longEdge) / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let clean = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
      let bounds = CGRect(origin: .zero, size: size)
      renderer.cgContext.setFillColor(CGColor(gray: 1, alpha: 1))
      renderer.fill(bounds)
      image.draw(in: bounds)
    }
    return try jpeg(clean, title: title)
  }

  private static func jpeg(_ image: UIImage, title: String) throws -> PickedFile {
    guard var data = image.jpegData(compressionQuality: 0.92) else {
      throw Failure("Couldn’t prepare this photo.")
    }
    if data.count > photoBudget, let smaller = image.jpegData(compressionQuality: 0.8) {
      data = smaller
    }
    return PickedFile(name: title + ".jpg", data: data)
  }
}

/// Photos supplies a temporary file. Read it during the transfer, before the
/// provider reclaims the URL, without requesting access to the full library.
private struct SelectedPhoto: Transferable {
  let file: PickedFile

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      let url = received.file
      return SelectedPhoto(file: try AttachmentInput.photo(
        url, title: url.deletingPathExtension().lastPathComponent))
    }
  }
}

private struct CapturePhoto: UIViewControllerRepresentable {
  let finish: (UIImage?) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.mediaTypes = [UTType.image.identifier]
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

  @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let finish: (UIImage?) -> Void
    init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      finish(info[.originalImage] as? UIImage)
    }
  }
}
