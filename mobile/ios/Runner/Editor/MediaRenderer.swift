import AVFoundation
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaRenderError: LocalizedError {
  case unreadable
  case exportFailed(String)

  var errorDescription: String? {
    switch self {
    case .unreadable: return "The file could not be read"
    case .exportFailed(let reason): return "The edited file could not be written: \(reason)"
    }
  }
}

struct EditStroke {
  let points: [CGPoint]
  let width: CGFloat
  let color: UInt32
}

struct EditSpec {
  var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
  var quarterTurns = 0
  var flipHorizontal = false
  var flipVertical = false
  var strokes: [EditStroke] = []
  var startMs: Int64?
  var endMs: Int64?

  init() {}

  init(_ map: [String: Any]) {
    if let c = map["crop"] as? [Double], c.count == 4 {
      crop = CGRect(x: c[0], y: c[1], width: c[2], height: c[3])
    }
    quarterTurns = (((map["quarterTurns"] as? Int ?? 0) % 4) + 4) % 4
    flipHorizontal = map["flipHorizontal"] as? Bool ?? false
    flipVertical = map["flipVertical"] as? Bool ?? false
    startMs = (map["startMs"] as? NSNumber)?.int64Value
    endMs = (map["endMs"] as? NSNumber)?.int64Value
    strokes = (map["strokes"] as? [[String: Any]] ?? []).map { stroke in
      let flat = stroke["points"] as? [Double] ?? []
      return EditStroke(
        points: stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) },
        width: CGFloat(stroke["width"] as? Double ?? 0),
        color: UInt32(truncatingIfNeeded: (stroke["color"] as? NSNumber)?.int64Value ?? 0)
      )
    }
  }

  var changesFrame: Bool {
    quarterTurns != 0 || flipHorizontal || flipVertical || crop != CGRect(x: 0, y: 0, width: 1, height: 1)
  }

  func pixelCrop(_ size: CGSize) -> CGRect {
    let left = min(max((crop.minX * size.width).rounded(), 0), size.width - 1)
    let top = min(max((crop.minY * size.height).rounded(), 0), size.height - 1)
    let right = min(max((crop.maxX * size.width).rounded(), left + 1), size.width)
    let bottom = min(max((crop.maxY * size.height).rounded(), top + 1), size.height)
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
}

enum MediaRenderer {
  private static let context = CIContext(options: [.cacheIntermediates: false])

  static func sha1(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = Insecure.SHA1()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return Data(hasher.finalize()).base64EncodedString()
  }

  static func imagePreview(input: URL, output: URL, maxPixels: Int) throws -> CGSize {
    let image = try uprightImage(input)
    let scale = min(1, CGFloat(maxPixels) / max(image.extent.width, image.extent.height))
    let scaled = onWhite(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
    try context.writeJPEGRepresentation(
      of: scaled.cropped(to: scaled.extent.integral),
      to: output,
      colorSpace: rgbSpace(image),
      options: [quality: 0.9]
    )
    return image.extent.size
  }

  static func renderImage(input: URL, directory: URL, spec: EditSpec, allowHEIC: Bool) throws -> URL {
    let base = try uprightImage(input)
    let size = base.extent.size
    let overlay = strokeOverlay(spec.strokes, size: size)
    var result = apply(spec, to: onWhite(base), overlay: overlay)

    var properties = base.properties
    properties[kCGImagePropertyOrientation as String] = 1
    properties[kCGImagePropertyMakerAppleDictionary as String] = nil
    if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
      tiff[kCGImagePropertyTIFFOrientation as String] = 1
      properties[kCGImagePropertyTIFFDictionary as String] = tiff
    }
    if var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
      exif[kCGImagePropertyExifPixelXDimension as String] = Int(result.extent.width)
      exif[kCGImagePropertyExifPixelYDimension as String] = Int(result.extent.height)
      properties[kCGImagePropertyExifDictionary as String] = exif
    }
    result = result.settingProperties(properties)

    var options: [CIImageRepresentationOption: Any] = [quality: 0.95]
    if #available(iOS 18.0, macOS 15.0, *), hasGainMap(input),
      let hdr = CIImage(contentsOf: input, options: [.applyOrientationProperty: true, .expandToHDR: true])
    {
      options[.hdrImage] = apply(spec, to: atOrigin(hdr), overlay: overlay)
    }

    let space = rgbSpace(base)
    if allowHEIC && isHEIC(input) {
      let output = directory.appendingPathComponent("edited.heic")
      do {
        try context.writeHEIFRepresentation(of: result, to: output, format: .RGBA8, colorSpace: space, options: options)
        return output
      } catch {
        try? FileManager.default.removeItem(at: output)
      }
    }
    let output = directory.appendingPathComponent("edited.jpg")
    try context.writeJPEGRepresentation(of: result, to: output, colorSpace: space, options: options)
    return output
  }

  private static let quality = CIImageRepresentationOption(
    rawValue: kCGImageDestinationLossyCompressionQuality as String
  )

  private static func uprightImage(_ url: URL) throws -> CIImage {
    guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !image.extent.isInfinite
    else { throw MediaRenderError.unreadable }
    return atOrigin(image).settingProperties(image.properties)
  }

  private static func atOrigin(_ image: CIImage) -> CIImage {
    image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
  }

  private static func onWhite(_ image: CIImage) -> CIImage {
    image.composited(over: CIImage(color: .white).cropped(to: image.extent))
  }

  private static func rgbSpace(_ image: CIImage) -> CGColorSpace {
    if let space = image.colorSpace, space.model == .rgb, space.supportsOutput { return space }
    return CGColorSpace(name: CGColorSpace.sRGB)!
  }

  private static func isHEIC(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let type = CGImageSourceGetType(source) as String?
    else { return false }
    return type == UTType.heic.identifier || type == UTType.heif.identifier
  }

  @available(iOS 18.0, macOS 15.0, *)
  static func hasGainMap(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
    return [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap].contains {
      CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), $0) != nil
    }
  }

  private static func apply(_ spec: EditSpec, to image: CIImage, overlay: CIImage?) -> CIImage {
    let size = image.extent.size
    var result = overlay.map { $0.composited(over: image) } ?? image
    let crop = spec.pixelCrop(size)
    result = atOrigin(
      result.cropped(to: CGRect(x: crop.minX, y: size.height - crop.maxY, width: crop.width, height: crop.height))
    )
    if spec.flipHorizontal { result = atOrigin(result.oriented(.upMirrored)) }
    if spec.flipVertical { result = atOrigin(result.oriented(.downMirrored)) }
    switch spec.quarterTurns {
    case 1: result = atOrigin(result.oriented(.right))
    case 2: result = atOrigin(result.oriented(.down))
    case 3: result = atOrigin(result.oriented(.left))
    default: break
    }
    return result
  }

  private static func strokeOverlay(_ strokes: [EditStroke], size: CGSize) -> CIImage? {
    let scaled = strokes.filter { !$0.points.isEmpty }.map { stroke in
      (
        points: stroke.points.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) },
        width: stroke.width * size.width,
        color: stroke.color
      )
    }
    var bounds = CGRect.null
    for stroke in scaled {
      for point in stroke.points {
        bounds = bounds.union(CGRect(origin: point, size: .zero).insetBy(dx: -stroke.width, dy: -stroke.width))
      }
    }
    bounds = bounds.intersection(CGRect(origin: .zero, size: size)).integral
    guard !bounds.isNull, bounds.width >= 1, bounds.height >= 1,
      let canvas = CGContext(
        data: nil,
        width: Int(bounds.width),
        height: Int(bounds.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return nil }

    canvas.translateBy(x: -bounds.minX, y: -bounds.minY)
    canvas.setLineCap(.round)
    canvas.setLineJoin(.round)
    for stroke in scaled {
      let argb = stroke.color
      let color = CGColor(
        srgbRed: CGFloat((argb >> 16) & 0xff) / 255,
        green: CGFloat((argb >> 8) & 0xff) / 255,
        blue: CGFloat(argb & 0xff) / 255,
        alpha: CGFloat((argb >> 24) & 0xff) / 255
      )
      let points = stroke.points
      if points.count == 1 {
        canvas.setFillColor(color)
        canvas.fillEllipse(
          in: CGRect(origin: points[0], size: .zero).insetBy(dx: -stroke.width / 2, dy: -stroke.width / 2)
        )
        continue
      }
      canvas.setStrokeColor(color)
      canvas.setLineWidth(stroke.width)
      canvas.move(to: points[0])
      for i in 1..<(points.count - 1) where points.count > 2 {
        let next = points[i + 1]
        canvas.addQuadCurve(
          to: CGPoint(x: (points[i].x + next.x) / 2, y: (points[i].y + next.y) / 2),
          control: points[i]
        )
      }
      canvas.addLine(to: points[points.count - 1])
      canvas.strokePath()
    }
    return canvas.makeImage().map {
      CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
    }
  }

  static func videoInfo(input: URL) async throws -> (size: CGSize, durationMs: Int64) {
    let asset = AVURLAsset(url: input)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaRenderError.unreadable }
    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
    let upright = CGRect(origin: .zero, size: size).applying(transform)
    let duration = try await asset.load(.duration)
    return (upright.size, Int64(duration.seconds * 1000))
  }

  static func videoFrame(input: URL, output: URL, atMs: Int64, maxPixels: Int, exact: Bool) throws {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: input))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
    if exact {
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = CMTime(value: 100, timescale: 1000)
    }
    let image = try generator.copyCGImage(at: CMTime(value: atMs, timescale: 1000), actualTime: nil)
    guard
      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw MediaRenderError.exportFailed("no destination") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw MediaRenderError.exportFailed("frame") }
  }

  static func renderVideo(
    input: URL,
    directory: URL,
    spec: EditSpec,
    onSession: (AVAssetExportSession) -> Void = { _ in }
  ) async throws -> URL {
    let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await asset.load(.duration)
    let preset = spec.changesFrame ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetPassthrough
    guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
      throw MediaRenderError.exportFailed("unsupported video")
    }
    let output = directory.appendingPathComponent("edited.mov")
    try? FileManager.default.removeItem(at: output)
    session.outputURL = output
    session.outputFileType = .mov
    session.directoryForTemporaryFiles = directory
    session.metadata = try await asset.load(.metadata)

    let start = spec.startMs.map { CMTime(value: $0, timescale: 1000) } ?? .zero
    let end = min(spec.endMs.map { CMTime(value: $0, timescale: 1000) } ?? duration, duration)
    session.timeRange = CMTimeRange(start: start, end: end)

    if spec.changesFrame {
      session.videoComposition = try await frameComposition(asset: asset, duration: duration, spec: spec)
    }

    onSession(session)
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      session.exportAsynchronously { done.resume() }
    }
    guard session.status == .completed else {
      throw MediaRenderError.exportFailed(session.error?.localizedDescription ?? "status \(session.status.rawValue)")
    }
    return output
  }

  private static func frameComposition(
    asset: AVURLAsset,
    duration: CMTime,
    spec: EditSpec
  ) async throws -> AVVideoComposition {
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaRenderError.unreadable }
    let (size, preferred, formats, rate) = try await track.load(
      .naturalSize, .preferredTransform, .formatDescriptions, .nominalFrameRate)
    let upright = CGRect(origin: .zero, size: size).applying(preferred)

    var crop = spec.pixelCrop(upright.size)
    crop.size.width = max(2, (crop.width / 2).rounded(.down) * 2)
    crop.size.height = max(2, (crop.height / 2).rounded(.down) * 2)

    var transform = preferred.concatenating(
      CGAffineTransform(translationX: -upright.minX - crop.minX, y: -upright.minY - crop.minY))
    if spec.flipHorizontal {
      transform = transform.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: crop.width, ty: 0))
    }
    if spec.flipVertical {
      transform = transform.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: crop.height))
    }
    var renderSize = crop.size
    for _ in 0..<spec.quarterTurns {
      transform = transform.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: renderSize.height, ty: 0))
      renderSize = CGSize(width: renderSize.height, height: renderSize.width)
    }

    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
    layer.setTransform(transform, at: .zero)
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
    instruction.layerInstructions = [layer]

    let composition = AVMutableVideoComposition(propertiesOf: asset)
    composition.instructions = [instruction]
    composition.renderSize = renderSize
    if !composition.frameDuration.isValid || composition.frameDuration.seconds <= 0 {
      composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(rate > 0 ? rate.rounded() : 30))
    }
    if let format = formats.first {
      func tag(_ key: CFString) -> String? {
        CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
      }
      if let primaries = tag(kCMFormatDescriptionExtension_ColorPrimaries),
        let transfer = tag(kCMFormatDescriptionExtension_TransferFunction),
        let matrix = tag(kCMFormatDescriptionExtension_YCbCrMatrix)
      {
        composition.colorPrimaries = primaries
        composition.colorTransferFunction = transfer
        composition.colorYCbCrMatrix = matrix
      }
    }
    return composition
  }
}
