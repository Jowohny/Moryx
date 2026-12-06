import Foundation

/// One model file Moryx downloads from Hugging Face. `filename` may contain folders (the repo's path);
/// `localName` places it elsewhere under the models folder when the repo path isn't where Moryx wants it.
nonisolated struct ModelFile: Sendable, Equatable {
    let id: String
    let repo: String
    var revision = "main"
    let filename: String
    var localName: String?
    let bytes: Int64
    let sha256: String

    var remoteURL: URL { URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(filename)")! }
    var localURL: URL { ModelStore.directory.appending(path: localName ?? filename) }
    /// Where a finished download waits while its hash is checked. The loader never looks here.
    var partialURL: URL { ModelStore.directory.appending(path: (localName ?? filename) + ".partial") }
    /// Resume data saved when a download is interrupted.
    var resumeURL: URL { ModelStore.directory.appending(path: id + ".resume") }
}

/// Where the downloaded models live (Application Support/Models, excluded from backup).
/// Sizes and SHA-256 are what the Hugging Face API reported on 2026-12-05.
nonisolated enum ModelStore {
    static let system2 = ModelFile(
        id: "system2", repo: "LiquidAI/LFM2.5-8B-A1B-GGUF", filename: "LFM2.5-8B-A1B-Q4_K_M.gguf",
        bytes: 5_155_564_768, sha256: "4923ec14f06b968b74d663e5949867d2d9c3bf13a20b8be1a9f9af39989b2bb0")

    /// System 1: d1-omni-600M's text path (trunk + decision head) as Core ML, from FluidInference at a pinned
    /// revision, plus the publisher's tokenizer. The package is compiled on the phone after download (`d1Compiled`).
    static let d1Package = "d1-omni-text.mlpackage"
    static let d1Compiled = "d1-omni-text.mlmodelc"
    static let d1Tokenizer = "d1-tokenizer"
    static let d1 = [
        ModelFile(id: "d1-manifest", repo: "FluidInference/d1-omni-600m-coreml",
                  revision: "8ae382b1f2e5b9b7e33008515a40df4ecdfcebdb", filename: "\(d1Package)/Manifest.json",
                  bytes: 617, sha256: "9f86e7c8f5a1e65d3656d050be5ba0c5d4842eaaba3de255029522ee82c3acab"),
        ModelFile(id: "d1-model", repo: "FluidInference/d1-omni-600m-coreml",
                  revision: "8ae382b1f2e5b9b7e33008515a40df4ecdfcebdb",
                  filename: "\(d1Package)/Data/com.apple.CoreML/model.mlmodel",
                  bytes: 2_617_758, sha256: "dcb6ee0574310a9d308a46722b201e28b18ff69acdcc21d19143f1cdc5dab8cf"),
        ModelFile(id: "d1-weights", repo: "FluidInference/d1-omni-600m-coreml",
                  revision: "8ae382b1f2e5b9b7e33008515a40df4ecdfcebdb",
                  filename: "\(d1Package)/Data/com.apple.CoreML/weights/weight.bin",
                  bytes: 761_724_608, sha256: "488fa28c27d64363f3c94ba6a99a2e34987b572785af64072d5045b84e80bbf9"),
        ModelFile(id: "d1-tokenizer", repo: "LiquidAI/d1-omni-600M", revision: "02b55d70",
                  filename: "tokenizer.json", localName: "\(d1Tokenizer)/tokenizer.json",
                  bytes: 4_733_371, sha256: "1efc3a6609abf6b63b1f47188d139f3b59973a6a434dffe970a7261a51ed2711"),
        ModelFile(id: "d1-tokenizer-config", repo: "LiquidAI/d1-omni-600M", revision: "02b55d70",
                  filename: "tokenizer_config.json", localName: "\(d1Tokenizer)/tokenizer_config.json",
                  bytes: 259, sha256: "03efc74b752b899b6292ff7e607738be59e6f206fec9aca32bbc05e9184090fc"),
    ]

    static var downloadable: [ModelFile] { [system2] + d1 }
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
    /// d1's package files count as ready once the package has been compiled (the package is then deleted).
    static func isReady(_ file: ModelFile) -> Bool {
        if file.localURL.path.contains("/\(d1Package)/"),
           FileManager.default.fileExists(atPath: directory.appending(path: d1Compiled).path) { return true }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.localURL.path)[.size] as? Int64) ?? nil
        return size == file.bytes
    }

    static var allReady: Bool { downloadable.allSatisfy(isReady) }

    /// Removes files in the models folder that no current model owns (models Moryx no longer uses).
    static func removeUnknownFiles() {
        // Top-level names only: a model kept in a folder (d1's package and tokenizer) keeps its whole folder.
        let top = { (url: URL) in String(url.path.dropFirst(directory.path.count + 1).split(separator: "/")[0]) }
        let known = Set(downloadable.flatMap { [$0.localURL, $0.partialURL, $0.resumeURL].map(top) } + [d1Compiled])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where !known.contains(name) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
