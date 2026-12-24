import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ ok: Bool, _ what: String) {
  print((ok ? "ok    " : "FAIL  ") + what)
  if !ok { failures += 1 }
}

let work = FileManager.default.temporaryDirectory.appendingPathComponent("editor-tests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func canvas(_ width: Int, _ height: Int) -> CGContext {
  CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func quadrants(_ width: Int, _ height: Int) -> CGImage {
  let c = canvas(width, height)
  let w = CGFloat(width) / 2
  let h = CGFloat(height) / 2
  let parts: [(CGFloat, CGFloat, [CGFloat])] = [
    (0, h, [1, 0, 0, 1]), (w, h, [0, 1, 0, 1]), (0, 0, [0, 0, 1, 1]), (w, 0, [1, 1, 0, 1]),
  ]
  for (x, y, color) in parts {
    c.setFillColor(CGColor(colorSpace: srgb, components: color)!)
    c.fill(CGRect(x: x, y: y, width: w, height: h))
  }
  return c.makeImage()!
}

func name(_ image: CGImage, _ x: Double, _ y: Double) -> String {
  let c = canvas(1, 1)
  let w = CGFloat(image.width)
  let h = CGFloat(image.height)
  c.interpolationQuality = .none
  c.draw(image, in: CGRect(x: -(CGFloat(x) * w).rounded(.down), y: -((1 - CGFloat(y)) * h).rounded(.down), width: w, height: h))
  let p = c.data!.assumingMemoryBound(to: UInt8.self)
  let on = (p[0] > 150, p[1] > 150, p[2] > 150)
  switch on {
  case (true, false, false): return "R"
  case (false, true, false): return "G"
  case (false, false, true): return "B"
  case (true, true, false): return "Y"
  case (true, true, true): return "W"
  case (false, false, false): return "K"
  default: return "?"
  }
}

func layout(_ image: CGImage) -> String {
  name(image, 0.25, 0.25) + name(image, 0.75, 0.25) + name(image, 0.25, 0.75) + name(image, 0.75, 0.75)
}

func load(_ url: URL) -> (CGImage, [String: Any], String) {
  let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
  return (
    CGImageSourceCreateImageAtIndex(source, 0, nil)!,
    CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [String: Any],
    CGImageSourceGetType(source)! as String
  )
}

func write(_ image: CGImage, _ file: String, _ type: UTType, orientation: Int) -> URL {
  let url = work.appendingPathComponent(file)
  let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
  let properties: [CFString: Any] = [
    kCGImagePropertyOrientation: orientation,
    kCGImagePropertyGPSDictionary: [
      kCGImagePropertyGPSLatitude: 49.5, kCGImagePropertyGPSLatitudeRef: "N",
      kCGImagePropertyGPSLongitude: 8.5, kCGImagePropertyGPSLongitudeRef: "E",
    ],
    kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
    kCGImagePropertyMakerAppleDictionary: ["17": "LIVE-ID"],
  ]
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  precondition(CGImageDestinationFinalize(destination))
  return url
}

func spec(_ map: [String: Any]) -> EditSpec { EditSpec(map) }

func render(_ input: URL, _ map: [String: Any]) throws -> (CGImage, [String: Any], String) {
  let directory = work.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return load(try MediaRenderer.renderImage(input: input, directory: directory, spec: spec(map), allowHEIC: true))
}

let jpeg = write(quadrants(400, 200), "a.jpg", .jpeg, orientation: 1)
let heic = write(quadrants(400, 200), "a.heic", .heic, orientation: 1)
let sideways = write(quadrants(400, 200), "b.jpg", .jpeg, orientation: 6)

for (label, input) in [("jpeg", jpeg), ("heic", heic)] {
  check(layout(try render(input, [:]).0) == "RGBY", "\(label) untouched")
  let right = try render(input, ["quarterTurns": 1])
  check(layout(right.0) == "BRYG" && right.0.width == 200 && right.0.height == 400, "\(label) clockwise turn")
  check(layout(try render(input, ["quarterTurns": 3]).0) == "GYRB", "\(label) counterclockwise turn")
  check(layout(try render(input, ["quarterTurns": 2]).0) == "YBGR", "\(label) half turn")
  check(layout(try render(input, ["flipHorizontal": true]).0) == "GRYB", "\(label) flip horizontal")
  check(layout(try render(input, ["flipVertical": true]).0) == "BYRG", "\(label) flip vertical")
  check(layout(try render(input, ["flipHorizontal": true, "quarterTurns": 1]).0) == "YGBR", "\(label) flip then turn")
  let crop = try render(input, ["crop": [0.5, 0.0, 0.5, 0.5]])
  check(layout(crop.0) == "GGGG" && crop.0.width == 200 && crop.0.height == 100, "\(label) crop")
  let cropTurn = try render(input, ["crop": [0.0, 0.0, 0.5, 1.0], "quarterTurns": 1])
  check(layout(cropTurn.0) == "BRBR" && cropTurn.0.width == 200 && cropTurn.0.height == 200, "\(label) crop then turn")
}

let out = try render(heic, ["quarterTurns": 1])
check(out.2 == UTType.heic.identifier, "heic stays heic")
let plain = try render(jpeg, ["quarterTurns": 1])
check(plain.2 == UTType.jpeg.identifier, "jpeg stays jpeg")
for (label, result) in [("heic", out), ("jpeg", plain)] {
  let gps = result.1[kCGImagePropertyGPSDictionary as String] as? [String: Any]
  let exif = result.1[kCGImagePropertyExifDictionary as String] as? [String: Any]
  check(abs((gps?[kCGImagePropertyGPSLatitude as String] as? Double ?? 0) - 49.5) < 0.001, "\(label) keeps place")
  check(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2024:05:06 07:08:09", "\(label) keeps date")
  check(result.1[kCGImagePropertyOrientation as String] as? Int ?? 1 == 1, "\(label) orientation reset")
  check(result.1[kCGImagePropertyMakerAppleDictionary as String] == nil, "\(label) drops the live photo id")
}

let upright = try render(sideways, [:])
check(layout(upright.0) == "BRYG" && upright.0.width == 200, "orientation tag is baked in")
let preview = work.appendingPathComponent("preview.jpg")
let size = try MediaRenderer.imagePreview(input: sideways, output: preview, maxPixels: 100)
check(size == CGSize(width: 200, height: 400) && load(preview).0.height == 100, "preview reports the full size")
check(layout(load(preview).0) == "BRYG", "preview is upright")

let black: [String: Any] = ["points": [0.1, 0.25, 0.4, 0.25], "width": 0.05, "color": NSNumber(value: 0xFF00_0000 as Int64)]
let drawn = try render(jpeg, ["strokes": [black]]).0
check(name(drawn, 0.25, 0.25) == "K", "stroke is where it was drawn")
check(name(drawn, 0.25, 0.4) == "R" && name(drawn, 0.6, 0.25) == "G", "nothing drawn elsewhere")
let drawnCrop = try render(jpeg, ["strokes": [black], "crop": [0.0, 0.0, 0.5, 0.5]]).0
check(name(drawnCrop, 0.5, 0.5) == "K" && name(drawnCrop, 0.5, 0.9) == "R", "stroke moves with the crop")
let dot: [String: Any] = ["points": [0.75, 0.75], "width": 0.1, "color": NSNumber(value: 0xFF00_0000 as Int64)]
let dotted = try render(sideways, ["strokes": [dot]]).0
check(name(dotted, 0.75, 0.75) == "K" && name(dotted, 0.75, 0.6) == "G", "dot on a rotated photo")

if #available(macOS 15.0, *) {
  let sdr = CIImage(cgImage: quadrants(400, 200))
  let hdr = sdr.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 2.0])
  let file = work.appendingPathComponent("hdr.heic")
  try CIContext().writeHEIFRepresentation(
    of: sdr, to: file, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
    options: [.hdrImage: hdr])
  if MediaRenderer.hasGainMap(file) {
    let directory = work.appendingPathComponent("hdr")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let edited = try MediaRenderer.renderImage(
      input: file, directory: directory, spec: spec(["quarterTurns": 1]), allowHEIC: true)
    check(MediaRenderer.hasGainMap(edited), "hdr survives an edit")
    check(layout(load(edited).0) == "BRYG", "hdr photo is turned")
  } else {
    print("skip  hdr, this machine writes no gain map")
  }
}

func makeVideo() async throws -> URL {
  let url = work.appendingPathComponent("in.mov")
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let input = AVAssetWriterInput(
    mediaType: .video,
    outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 320,
      AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 300],
    ])
  input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 320, ty: 0)
  let place = AVMutableMetadataItem()
  place.identifier = .quickTimeMetadataLocationISO6709
  place.value = "+49.5000+008.5000/" as NSString
  writer.metadata = [place]
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(
    assetWriterInput: input,
    sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 320,
    ])
  writer.add(input)
  writer.startWriting()
  writer.startSession(atSourceTime: .zero)
  let context = CIContext()
  let early = CIImage(cgImage: quadrants(640, 320))
  let late = CIImage(color: .white).cropped(to: early.extent)
  for i in 0..<90 {
    while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
    context.render(i < 60 ? early : late, to: buffer!, bounds: early.extent, colorSpace: srgb)
    adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
  }
  input.markAsFinished()
  await writer.finishWriting()
  precondition(writer.status == .completed)
  return url
}

func frame(_ video: URL, _ ms: Int64) throws -> CGImage {
  let url = work.appendingPathComponent("\(UUID().uuidString).jpg")
  try MediaRenderer.videoFrame(input: video, output: url, atMs: ms, maxPixels: 1000, exact: true)
  return load(url).0
}

func renderVideo(_ input: URL, _ map: [String: Any]) async throws -> URL {
  let directory = work.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return try await MediaRenderer.renderVideo(input: input, directory: directory, spec: spec(map))
}

let video = try await makeVideo()
let info = try await MediaRenderer.videoInfo(input: video)
check(info.size == CGSize(width: 320, height: 640) && abs(info.durationMs - 3000) < 50, "video info")
check(layout(try frame(video, 500)) == "BRYG", "video preview is upright")

let trimmed = try await renderVideo(video, ["startMs": 1500, "endMs": 2500])
let trimmedInfo = try await MediaRenderer.videoInfo(input: trimmed)
check(abs(trimmedInfo.durationMs - 1000) < 70, "trim length \(trimmedInfo.durationMs) ms")
check(trimmedInfo.size == info.size, "trim keeps the orientation")
check(layout(try frame(trimmed, 100)) == "BRYG", "trim starts at the right moment")
check(layout(try frame(trimmed, 800)) == "WWWW", "trim ends at the right moment")
let places = try await AVURLAsset(url: trimmed).load(.metadata).filter {
  $0.identifier == .quickTimeMetadataLocationISO6709
}
check(!places.isEmpty, "trim keeps the place")

let cropped = try await renderVideo(video, ["crop": [0.0, 0.0, 1.0, 0.5], "startMs": 1000, "endMs": 1800])
let croppedInfo = try await MediaRenderer.videoInfo(input: cropped)
check(croppedInfo.size == CGSize(width: 320, height: 320), "crop size \(croppedInfo.size)")
check(abs(croppedInfo.durationMs - 800) < 70, "crop and trim length \(croppedInfo.durationMs) ms")
check(layout(try frame(cropped, 300)) == "BRBR", "crop shows the right part")
let turned = try await renderVideo(video, ["quarterTurns": 1])
check(try await MediaRenderer.videoInfo(input: turned).size == CGSize(width: 640, height: 320), "turned video size")
check(layout(try frame(turned, 300)) == "YBGR", "turned video")
check(layout(try frame(try await renderVideo(video, ["flipHorizontal": true]), 300)) == "RBGY", "mirrored video")

let known = work.appendingPathComponent("abc")
try Data("abc".utf8).write(to: known)
check(try MediaRenderer.sha1(of: known) == "qZk+NkcGgWq6PiVxeFDCbJzQ2J0=", "checksum")

try? FileManager.default.removeItem(at: work)
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
