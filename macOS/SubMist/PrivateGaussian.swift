import AppKit

/// The only file that uses private API: `CABackdropLayer` and `CAFilter`, for a blur with adjustable strength.
/// A macOS update may remove them, so callers must check `isAvailable` and fall back to another style.
@MainActor
enum PrivateGaussian {
  static let isAvailable = makeLayer(radius: 1) != nil

  static func makeLayer(radius: Double) -> CALayer? {
    let create = NSSelectorFromString("filterWithType:")
    guard let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type,
      let filterClass = NSClassFromString("CAFilter") as? NSObject.Type, filterClass.responds(to: create),
      let filter = filterClass.perform(create, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject
    else { return nil }
    filter.setValue(radius, forKey: "inputRadius")
    filter.setValue(true, forKey: "inputNormalizeEdges")
    let layer = backdropClass.init()
    layer.setValue(true, forKey: "windowServerAware")
    layer.filters = [filter]
    return layer
  }

  static func setRadius(_ radius: Double, on layer: CALayer) {
    layer.setValue(radius, forKeyPath: "filters.gaussianBlur.inputRadius")
  }
}
