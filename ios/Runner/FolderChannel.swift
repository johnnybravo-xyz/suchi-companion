import CryptoKit
import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Reads a user-picked folder through a security-scoped bookmark. The app only
/// ever sees the folder the user chose in Files.
final class FolderChannel: NSObject, UIDocumentPickerDelegate {
  private static let channelName = "page.suchi.companion/folders"
  private static let storeName = "suchi-folder-imports"
  private static let maximumEntries = 10_000

  private enum FolderError: Error {
    case accessLost
    case badRequest
    case tooLarge
  }

  private let fileManager = FileManager.default
  private let workQueue = DispatchQueue(label: "page.suchi.companion.folder-work", qos: .userInitiated)
  private var pendingPick: (picker: UIDocumentPickerViewController, result: FlutterResult)?

  override init() {
    super.init()
    // One queue per process. A later engine may start while Dart still owns
    // a completed copy, so sweep previous-launch orphans only at startup.
    workQueue.async {
      guard let store = try? self.storeDirectory(),
        let files = try? self.fileManager.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
      else { return }
      for file in files { try? self.fileManager.removeItem(at: file) }
    }
  }

  func register(binaryMessenger: FlutterBinaryMessenger, headless: Bool) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { call, result in
      if headless && call.method == "pick" {
        result(FlutterError(
          code: "folder_pick_unavailable",
          message: String(localized: "folder.pickerRequiresApp"),
          details: ["retryable": true]
        ))
        return
      }
      if headless && ["list", "hash", "copy"].contains(call.method)
        && !UIApplication.shared.isProtectedDataAvailable {
        result(FlutterError(
          code: "folder_read_failed",
          message: String(localized: "folder.unlockDevice"),
          details: ["retryable": true]
        ))
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pick":
      pick(result: result)
    case "list":
      background(result) {
        guard let extensions = arguments["extensions"] as? [String] else { throw FolderError.badRequest }
        return try self.withFolder(arguments) { root in
          try self.list(root: root, extensions: Set(extensions.map { $0.lowercased() }))
        }
      }
    case "hash":
      background(result) {
        try self.withFolder(arguments) { root in
          let digest = try self.stream(from: try self.entry(arguments, in: root), to: nil)
          return ["sha256": digest.sha256, "size": digest.size]
        }
      }
    case "copy":
      background(result) {
        try self.withFolder(arguments) { root in
          let store = try self.storeDirectory()
          try SuchiWritableStorage.requireCapacity(at: store, byteCount: SuchiShareConstants.maximumItemBytes)
          let destination = store.appendingPathComponent(UUID().uuidString.lowercased())
          do {
            let digest = try self.stream(from: try self.entry(arguments, in: root), to: destination)
            return ["path": destination.path, "sha256": digest.sha256, "size": digest.size]
          } catch {
            try? self.fileManager.removeItem(at: destination)
            throw error
          }
        }
      }
    case "discard":
      background(result) {
        guard let path = arguments["path"] as? String else { throw FolderError.badRequest }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard file.deletingLastPathComponent().path == (try self.storeDirectory()).standardizedFileURL.path else {
          throw FolderError.badRequest
        }
        try? self.fileManager.removeItem(at: file)
        return nil
      }
    case "forget":
      // Bookmarks live in Dart storage; deleting them there releases access.
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func pick(result: @escaping FlutterResult) {
    guard pendingPick == nil else {
      result(FlutterError(code: "folder_pick_busy", message: String(localized: "folder.pickerBusy"), details: nil))
      return
    }
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first(where: \.isKeyWindow)
    guard let presenter = window?.rootViewController, presenter.presentedViewController == nil else {
      result(FlutterError(
        code: "folder_pick_unavailable",
        message: String(localized: "files.openFailed"),
        details: ["retryable": true]
      ))
      return
    }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.allowsMultipleSelection = false
    picker.delegate = self
    pendingPick = (picker, result)
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let pending = pendingPick, pending.picker === controller else { return }
    pendingPick = nil
    guard let folder = urls.first else {
      pending.result(nil)
      return
    }
    let granted = folder.startAccessingSecurityScopedResource()
    defer { if granted { folder.stopAccessingSecurityScopedResource() } }
    do {
      let bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      pending.result([
        "platform_ref": bookmark.base64EncodedString(),
        "display_name": folder.lastPathComponent.isEmpty ? String(localized: "folder.defaultName") : folder.lastPathComponent,
      ])
    } catch {
      pending.result(FlutterError(code: "folder_pick_failed", message: String(localized: "folder.accessFailed"), details: nil))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let pending = pendingPick, pending.picker === controller else { return }
    pendingPick = nil
    pending.result(nil)
  }

  private func background(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    workQueue.async {
      let value: Any?
      do {
        value = try work()
      } catch FolderError.accessLost {
        value = FlutterError(code: "folder_access_lost", message: String(localized: "folder.accessLost"), details: nil)
      } catch FolderError.badRequest {
        value = FlutterError(code: "bad_folder_request", message: String(localized: "folder.requestInvalid"), details: nil)
      } catch FolderError.tooLarge {
        value = FlutterError(code: "payload_too_large", message: String(localized: "folder.fileTooLarge"), details: nil)
      } catch SuchiShareStorageError.storageUnavailable {
        value = FlutterError(code: "storage_full", message: String(localized: "folder.storageFull"), details: ["retryable": true])
      } catch {
        value = FlutterError(code: "folder_read_failed", message: String(localized: "folder.readFailed"), details: ["retryable": true])
      }
      DispatchQueue.main.async { result(value) }
    }
  }

  private func withFolder(_ arguments: [String: Any], _ body: (URL) throws -> Any?) throws -> Any? {
    guard
      let reference = arguments["platform_ref"] as? String,
      let bookmark = Data(base64Encoded: reference)
    else {
      throw FolderError.badRequest
    }
    var stale = false
    guard
      let root = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI, bookmarkDataIsStale: &stale),
      !stale,
      root.startAccessingSecurityScopedResource()
    else {
      throw FolderError.accessLost
    }
    defer { root.stopAccessingSecurityScopedResource() }
    return try body(root.standardizedFileURL)
  }

  private func list(root: URL, extensions: Set<String>) throws -> [String: Any] {
    let keys: [URLResourceKey] = [
      .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey,
    ]
    guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys) else {
      throw FolderError.accessLost
    }
    var entries: [[String: Any]] = []
    var hidden = 0
    var unsupported = 0
    var tooLarge = 0
    var unavailablePaths: [String] = []
    var truncated = false
    let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
    for case let url as URL in enumerator {
      let values = try url.resourceValues(forKeys: Set(keys))
      if url.lastPathComponent.hasPrefix(".") {
        hidden += 1
        if values.isDirectory == true { enumerator.skipDescendants() }
        continue
      }
      if values.isDirectory == true { continue }
      if values.isSymbolicLink == true || values.isRegularFile != true {
        unsupported += 1
        continue
      }
      guard extensions.contains("." + url.pathExtension.lowercased()) else {
        unsupported += 1
        continue
      }
      if entries.count + unavailablePaths.count >= Self.maximumEntries {
        truncated = true
        break
      }
      let path = url.standardizedFileURL.path
      guard path.hasPrefix(rootPath) else { continue }
      let relativePath = String(path.dropFirst(rootPath.count))
      if let status = values.ubiquitousItemDownloadingStatus, status != .current {
        unavailablePaths.append(relativePath)
        continue
      }
      let size = Int64(values.fileSize ?? 0)
      if size <= 0 {
        unsupported += 1
        continue
      }
      if size > SuchiShareConstants.maximumItemBytes {
        tooLarge += 1
        continue
      }
      entries.append([
        "entry_ref": relativePath,
        "relative_path": relativePath,
        "size": size,
        "mtime_ms": Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
      ])
    }
    return [
      "entries": entries,
      "skipped": [
        "hidden": hidden,
        "unsupported": unsupported,
        "too_large": tooLarge,
        "not_downloaded": unavailablePaths.count,
      ],
      "unavailable_paths": unavailablePaths,
      "truncated": truncated,
    ]
  }

  private func entry(_ arguments: [String: Any], in root: URL) throws -> URL {
    guard
      let relativePath = arguments["entry_ref"] as? String,
      !relativePath.isEmpty,
      !relativePath.hasPrefix("/"),
      !relativePath.split(separator: "/").contains("..")
    else {
      throw FolderError.badRequest
    }
    let file = root.appendingPathComponent(relativePath).standardizedFileURL
    // Invariant: entries must stay inside the bookmarked folder.
    guard file.path.hasPrefix(root.path + "/") else { throw FolderError.badRequest }
    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else { throw FolderError.badRequest }
    return file
  }

  private func stream(from source: URL, to destination: URL?) throws -> (sha256: String, size: Int64) {
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    var output: FileHandle?
    if let destination {
      guard fileManager.createFile(
        atPath: destination.path,
        contents: nil,
        attributes: [.protectionKey: FileProtectionType.complete]
      ) else {
        throw SuchiShareStorageError.storageUnavailable
      }
      output = try FileHandle(forWritingTo: destination)
    }
    defer { try? output?.close() }
    var digest = SHA256()
    var size: Int64 = 0
    while let chunk = try input.read(upToCount: SuchiShareConstants.copyBufferSize), !chunk.isEmpty {
      size += Int64(chunk.count)
      guard size <= SuchiShareConstants.maximumItemBytes else { throw FolderError.tooLarge }
      digest.update(data: chunk)
      try output?.write(contentsOf: chunk)
    }
    try output?.synchronize()
    let hex = digest.finalize().map { String(format: "%02x", $0) }.joined()
    return (hex, size)
  }

  private func storeDirectory() throws -> URL {
    let support = try fileManager.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )
    let store = support.appendingPathComponent(Self.storeName, isDirectory: true)
    try SuchiShareStorage.createProtectedDirectory(store)
    return store
  }
}
