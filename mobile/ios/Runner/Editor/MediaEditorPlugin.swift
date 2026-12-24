import AVFoundation
import Flutter
import Photos
import UniformTypeIdentifiers

final class MediaEditorPlugin {
  private struct Failure: Error {
    let code: String
    let message: String
  }

  private static let channelName = "immich/media_editor"
  private var exportSession: AVAssetExportSession?

  static func register(messenger: FlutterBinaryMessenger) {
    let plugin = MediaEditorPlugin()
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      if call.method == "progress" {
        return result(Double(plugin.exportSession?.progress ?? 0))
      }
      if call.method == "cancel" {
        plugin.exportSession?.cancelExport()
        return result(nil)
      }
      Task.detached(priority: .userInitiated) {
        let reply: Any?
        do {
          reply = try await plugin.handle(call.method, args)
        } catch let failure as Failure {
          reply = FlutterError(code: failure.code, message: failure.message, details: nil)
        } catch let error as PHPhotosError where error.code == .userCancelled {
          reply = FlutterError(code: "cancelled", message: error.localizedDescription, details: nil)
        } catch {
          reply = FlutterError(code: "failed", message: error.localizedDescription, details: nil)
        }
        await MainActor.run { result(reply) }
      }
    }
  }

  private func handle(_ method: String, _ args: [String: Any]) async throws -> Any? {
    switch method {
    case "exportLocal":
      return try await exportLocal(id: string(args, "id"), directory: url(args, "directory")).path
    case "prepare":
      return try await prepare(args)
    case "videoFrame":
      let output = try url(args, "output")
      try MediaRenderer.videoFrame(
        input: url(args, "input"),
        output: output,
        atMs: (args["atMs"] as? NSNumber)?.int64Value ?? 0,
        maxPixels: args["maxPixels"] as? Int ?? 1600,
        exact: args["exact"] as? Bool ?? true
      )
      return output.path
    case "render":
      return try await render(args)
    case "replaceLocal":
      return try await replaceLocal(id: string(args, "id"), file: url(args, "file"))
    case "saveCopy":
      return try await saveCopy(
        sourceId: string(args, "id"),
        file: url(args, "file"),
        name: string(args, "name"),
        isVideo: args["isVideo"] as? Bool ?? false
      )
    case "deleteLocal":
      return try await deleteLocal(ids: args["ids"] as? [String] ?? [])
    default:
      throw Failure(code: "unknown", message: "Unknown method \(method)")
    }
  }

  private func string(_ args: [String: Any], _ key: String) throws -> String {
    guard let value = args[key] as? String else { throw Failure(code: "failed", message: "Missing \(key)") }
    return value
  }

  private func url(_ args: [String: Any], _ key: String) throws -> URL {
    URL(fileURLWithPath: try string(args, key))
  }

  private func find(_ id: String) throws -> PHAsset {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
      throw Failure(code: "missing", message: "This item is no longer in the photo library")
    }
    return asset
  }

  private func exportLocal(id: String, directory: URL) async throws -> URL {
    guard let resource = try find(id).getResource() else {
      throw Failure(code: "missing", message: "The photo library has no file for this item")
    }
    let ext = (resource.originalFilename as NSString).pathExtension
    let output = directory.appendingPathComponent("source").appendingPathExtension(ext.isEmpty ? "bin" : ext)
    try? FileManager.default.removeItem(at: output)
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    try await PHAssetResourceManager.default().writeData(for: resource, toFile: output, options: options)
    return output
  }

  private func prepare(_ args: [String: Any]) async throws -> [String: Any] {
    let input = try url(args, "input")
    let preview = try url(args, "directory").appendingPathComponent("preview.jpg")
    if args["isVideo"] as? Bool ?? false {
      let info = try await MediaRenderer.videoInfo(input: input)
      try MediaRenderer.videoFrame(input: input, output: preview, atMs: 0, maxPixels: 1600, exact: false)
      return [
        "preview": preview.path, "width": Int(info.size.width), "height": Int(info.size.height),
        "durationMs": info.durationMs,
      ]
    }
    let size = try autoreleasepool { try MediaRenderer.imagePreview(input: input, output: preview, maxPixels: 2400) }
    return ["preview": preview.path, "width": Int(size.width), "height": Int(size.height), "durationMs": 0]
  }

  private func render(_ args: [String: Any]) async throws -> [String: Any] {
    let input = try url(args, "input")
    let directory = try url(args, "directory")
    let spec = EditSpec(args["spec"] as? [String: Any] ?? [:])
    let output: URL
    if args["isVideo"] as? Bool ?? false {
      defer { exportSession = nil }
      output = try await MediaRenderer.renderVideo(input: input, directory: directory, spec: spec) {
        self.exportSession = $0
      }
    } else {
      var allowHEIC = false
      if #available(iOS 17, *) { allowHEIC = true }
      output = try autoreleasepool {
        try MediaRenderer.renderImage(input: input, directory: directory, spec: spec, allowHEIC: allowHEIC)
      }
    }
    return ["path": output.path, "checksum": try MediaRenderer.sha1(of: output)]
  }

  private func replaceLocal(id: String, file: URL) async throws -> [String: Any] {
    let asset = try find(id)
    guard asset.canPerform(.content) else {
      throw Failure(code: "readonly", message: "Photos does not allow changes to this item")
    }
    let options = PHContentEditingInputRequestOptions()
    options.isNetworkAccessAllowed = true
    options.canHandleAdjustmentData = { _ in true }
    let input: PHContentEditingInput = try await withCheckedThrowingContinuation { done in
      asset.requestContentEditingInput(with: options) { input, info in
        if let input {
          done.resume(returning: input)
        } else {
          let error = info[PHContentEditingInputErrorKey] as? Error
          done.resume(
            throwing: error ?? Failure(code: "failed", message: "Photos did not open this item for editing"))
        }
      }
    }
    let output = PHContentEditingOutput(contentEditingInput: input)
    output.adjustmentData = PHAdjustmentData(
      formatIdentifier: "app.immich.editor", formatVersion: "1", data: Data("{\"baked\":true}".utf8))
    var destination = output.renderedContentURL
    if #available(iOS 17, *), file.pathExtension.lowercased() == "heic" {
      destination = try output.renderedContentURL(for: .heic)
    }
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.copyItem(at: file, to: destination)
    try await PHPhotoLibrary.shared().performChanges {
      PHAssetChangeRequest(for: asset).contentEditingOutput = output
    }
    return try await stored(id)
  }

  private func saveCopy(sourceId: String, file: URL, name: String, isVideo: Bool) async throws -> [String: Any] {
    let source = try find(sourceId)
    var newId: String?
    try await PHPhotoLibrary.shared().performChanges {
      let request = PHAssetCreationRequest.forAsset()
      let options = PHAssetResourceCreationOptions()
      options.originalFilename = name
      request.addResource(with: isVideo ? .video : .photo, fileURL: file, options: options)
      request.creationDate = source.creationDate
      request.location = source.location
      guard let placeholder = request.placeholderForCreatedAsset else { return }
      newId = placeholder.localIdentifier
      let albums = PHAssetCollection.fetchAssetCollectionsContaining(source, with: .album, options: nil)
      albums.enumerateObjects { album, _, _ in
        if album.assetCollectionSubtype != .albumCloudShared, album.canPerform(.addContent) {
          PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
        }
      }
    }
    guard let newId else { throw Failure(code: "failed", message: "Photos did not save the copy") }
    return try await stored(newId)
  }

  private func stored(_ id: String) async throws -> [String: Any] {
    guard let resource = try find(id).getResource() else { return ["id": id] }
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: copy) }
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    try await PHAssetResourceManager.default().writeData(for: resource, toFile: copy, options: options)
    return ["id": id, "checksum": try MediaRenderer.sha1(of: copy)]
  }

  private func deleteLocal(ids: [String]) async throws -> [String] {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    if assets.count > 0 {
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest.deleteAssets(assets)
      }
    }
    return ids
  }
}
