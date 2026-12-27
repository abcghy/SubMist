import Foundation
import SubMistCore

struct ProfileFile {
  static let standard = ProfileFile(url: URL.applicationSupportDirectory.appending(path: "SubMist/profiles.json"))
  let url: URL

  func load() throws -> AppProfileStore {
    do {
      return try JSONDecoder().decode(AppProfileStore.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return AppProfileStore()
    }
  }

  func write(_ profiles: AppProfileStore) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(profiles).write(to: url, options: .atomic)
  }
}
