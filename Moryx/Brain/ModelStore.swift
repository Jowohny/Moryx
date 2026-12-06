import Foundation

/// One model file Moryx downloads from Hugging Face.
nonisolated struct ModelFile: Sendable, Equatable {
    let id: String
    let repo: String
    let filename: String
    let bytes: Int64
    let sha256: String

    var remoteURL: URL { URL(string: "https://huggingface.co/\(repo)/resolve/main/\(filename)")! }
    var localURL: URL { ModelStore.directory.appending(path: filename) }
    /// Where a finished download waits while its hash is checked. The loader never looks here.
    var partialURL: URL { ModelStore.directory.appending(path: filename + ".partial") }
    /// Resume data saved when a download is interrupted.
    var resumeURL: URL { ModelStore.directory.appending(path: id + ".resume") }
}

/// Where the downloaded models live (Application Support/Models, excluded from backup).
/// Sizes and SHA-256 are what the Hugging Face API reported on 2026-12-05.
nonisolated enum ModelStore {
    static let system2 = ModelFile(
        id: "system2", repo: "LiquidAI/LFM2.5-8B-A1B-GGUF", filename: "LFM2.5-8B-A1B-Q4_K_M.gguf",
        bytes: 5_155_564_768, sha256: "4923ec14f06b968b74d663e5949867d2d9c3bf13a20b8be1a9f9af39989b2bb0")
    static let drafter = ModelFile(
        id: "drafter", repo: "LiquidAI/LFM2.5-8B-A1B-DSpark-GGUF", filename: "LFM2.5-8B-A1B-DSpark-Q8_0.gguf",
        bytes: 356_491_104, sha256: "78c6edb3ec97d54fa2e6ec1ba44c394db0a1ae62fcd854d2193389c1295e0a6d")

    static var downloadable: [ModelFile] { [system2, drafter] }
    static var totalBytes: Int64 { downloadable.reduce(0) { $0 + $1.bytes } }

    static var directory: URL {
        var url = URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return url
    }

    /// The final file exists with the expected size. Hashing happened before it was moved here.
    static func isReady(_ file: ModelFile) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.localURL.path)[.size] as? Int64) ?? nil
        return size == file.bytes
    }

    static var allReady: Bool { downloadable.allSatisfy(isReady) }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
