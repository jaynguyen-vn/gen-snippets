import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// JSON carries attachment bytes in the existing data field. Local snippets own flat files instead.
struct PortableAttachments {
  let directory: URL
  private var recordCreation: ((URL) -> Void)?

  init(directory: URL) {
    self.directory = directory
  }

  func encode(_ items: [RichContentItem]) throws -> [RichContentItem] {
    try items.map { item in
      guard item.type != .plainText, item.type != .url else { return item }
      var result = item
      let data = try bytes(for: item)
      try validate(data, type: item.type)
      result.data = data.base64EncodedString()
      return result
    }
  }

  /// Roll back only files created by this import, even when a later snippet fails.
  func withImport<T>(_ body: (PortableAttachments) throws -> T) rethrows -> T {
    var files: [URL] = []
    var staged = self
    staged.recordCreation = { files.append($0) }
    do {
      return try body(staged)
    } catch {
      for url in files {
        do {
          try FileManager.default.removeItem(at: url)
        } catch {
          print("[PortableAttachments] Could not remove an incomplete import file")
        }
      }
      throw error
    }
  }

  func decode(_ items: [RichContentItem], snippetId: String) throws -> [RichContentItem] {
    guard let recordCreation = recordCreation else {
      return try withImport { try $0.decode(items, snippetId: snippetId) }
    }
    return try items.map { item in
      guard item.type != .plainText, item.type != .url else { return item }
      guard !snippetId.isEmpty, !snippetId.contains("/"), !snippetId.contains("\0") else {
        throw AttachmentError.invalid
      }

      let data = try bytes(for: item)
      try validate(data, type: item.type)
      // Legacy IDs can contain underscores or exceed a filesystem component's length.
      let prefix = isFileName(snippetId) && snippetId.utf8.count <= 48 && !snippetId.hasPrefix(".")
        ? snippetId : "attachment"
      let name = "\(prefix)_\(UUID().uuidString)\(suffix(for: item))"
      let url = directory.appendingPathComponent(name, isDirectory: false)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
      guard descriptor >= 0 else { throw AttachmentError.writeFailed }
      recordCreation(url)
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try handle.write(contentsOf: data)
      try handle.close()

      var result = item
      result.data = url.path
      return result
    }
  }

  private func bytes(for item: RichContentItem) throws -> Data {
    let prefix = directory.path + "/"
    let bytes: Data
    if item.data.hasPrefix(prefix) {
      // Older archives kept absolute paths. Only a direct child of our store may be read.
      let name = String(item.data.dropFirst(prefix.count))
      guard isFileName(name) else { throw AttachmentError.invalid }
      let url = directory.appendingPathComponent(name, isDirectory: false)
      let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard descriptor >= 0 else { throw AttachmentError.unavailable }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      var attributes = stat()
      guard fstat(descriptor, &attributes) == 0,
            attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
        throw AttachmentError.unavailable
      }
      bytes = try handle.readToEnd() ?? Data()
    } else {
      // A leading slash is also valid Base64, for example JPEG's /9j/ prefix.
      guard let decoded = Data(base64Encoded: item.data) else { throw AttachmentError.invalid }
      bytes = decoded
    }
    guard !bytes.isEmpty || item.type == .file else { throw AttachmentError.invalid }
    return bytes
  }

  private func validate(_ data: Data, type: RichContentType) throws {
    switch type {
    case .image:
      guard NSImage(data: data) != nil else { throw AttachmentError.invalid }
    case .inlineRichText:
      guard (try? NSAttributedString(
        data: data, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil
      )) != nil else { throw AttachmentError.invalid }
    case .plainText, .url, .file:
      break
    }
  }

  private func isFileName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." &&
      !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0 == "\0" }
  }

  private func suffix(for item: RichContentItem) -> String {
    if item.type == .inlineRichText { return ".rtfd" }
    if item.type == .file, let name = item.fileName, name.utf8.count <= 160, isFileName(name) {
      return "_\(name)"
    }
    if let ext = UTType(mimeType: item.mimeType)?.preferredFilenameExtension {
      return ".\(ext)"
    }
    return item.type == .image ? ".png" : ""
  }

  private enum AttachmentError: LocalizedError {
    case invalid, unavailable, writeFailed

    var errorDescription: String? {
      switch self {
      case .invalid: return "An attachment is invalid or references a file outside GenSnippets."
      case .unavailable: return "An attachment is missing or unreadable. Check the original snippet and try again."
      case .writeFailed: return "Could not save an attachment. Check available disk space and try again."
      }
    }
  }
}
