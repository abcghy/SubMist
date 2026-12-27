import AppKit

/// Where downloaded clips, frames and results live. Never inside the repository: the frames are
/// other people's copyrighted pictures.
public let samples = ProcessInfo.processInfo.environment["SUBMIST_SAMPLES"] ?? "/tmp/submist-ocr-samples"

public func load(_ path: String) -> CGImage? {
  guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
  return CGImageSourceCreateImageAtIndex(s, 0, nil)
}

public func save(_ image: CGImage, _ path: String) {
  try? FileManager.default.createDirectory(
    atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
  try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: path))
}

public func context(_ width: Int, _ height: Int) -> CGContext {
  CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

public func scaled(_ image: CGImage, width: Int) -> CGImage {
  let height = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
  let c = context(width, height)
  c.interpolationQuality = .high
  c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  return c.makeImage()!
}

/// Every clip that has frames, with its frame files in order.
public func clips(_ root: String = samples + "/frames") -> [(name: String, frames: [String])] {
  let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
  return names.sorted().compactMap { name in
    let dir = root + "/" + name
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
      .filter { $0.hasSuffix(".png") }.sorted()
    return files.isEmpty ? nil : (name, files.map { dir + "/" + $0 })
  }
}
