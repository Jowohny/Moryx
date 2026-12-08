import CoreML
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

    /// Tool retrieval: Qwen3-Embedding-0.6B as an 8-bit Core ML package for the Neural Engine (erjigit17's
    /// quantization of neuradex's conversion, pinned), plus Qwen's own tokenizer. Compiled on the phone like d1.
    static let embedPackage = "qwen3-embedding.mlpackage"
    static let embedCompiled = "qwen3-embedding.mlmodelc"
    static let embedTokenizer = "qwen3-embedding-tokenizer"
    static let embed = [
        ModelFile(id: "embed-manifest", repo: "erjigit17/qwen3-embedding-0.6b-ane-coreml-8bit",
                  revision: "78fd9fc74a9a38682f952b447ed84043fa879e0e",
                  filename: "qwen3-b1_s128-8bit.mlpackage/Manifest.json", localName: "\(embedPackage)/Manifest.json",
                  bytes: 617, sha256: "455eb2d5806f118b51fab989fbb6d3057757024bbd4168996b150a939602dd31"),
        ModelFile(id: "embed-model", repo: "erjigit17/qwen3-embedding-0.6b-ane-coreml-8bit",
                  revision: "78fd9fc74a9a38682f952b447ed84043fa879e0e",
                  filename: "qwen3-b1_s128-8bit.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                  localName: "\(embedPackage)/Data/com.apple.CoreML/model.mlmodel",
                  bytes: 645_191, sha256: "7d24aa9fc46fcea3d17af383e316ee119a2187606c1c6c39039edbc4cbcf0094"),
        ModelFile(id: "embed-weights", repo: "erjigit17/qwen3-embedding-0.6b-ane-coreml-8bit",
                  revision: "78fd9fc74a9a38682f952b447ed84043fa879e0e",
                  filename: "qwen3-b1_s128-8bit.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
                  localName: "\(embedPackage)/Data/com.apple.CoreML/weights/weight.bin",
                  bytes: 596_927_872, sha256: "a27e83e63117af006e601b36955c7539a2b5e4f8ab2984691f8845dcec4a16a0"),
        ModelFile(id: "embed-tokenizer", repo: "Qwen/Qwen3-Embedding-0.6B",
                  revision: "97b0c614be4d77ee51c0cef4e5f07c00f9eb65b3",
                  filename: "tokenizer.json", localName: "\(embedTokenizer)/tokenizer.json",
                  bytes: 11_423_705, sha256: "def76fb086971c7867b829c23a26261e38d9d74e02139253b38aeb9df8b4b50a"),
        ModelFile(id: "embed-tokenizer-config", repo: "Qwen/Qwen3-Embedding-0.6B",
                  revision: "97b0c614be4d77ee51c0cef4e5f07c00f9eb65b3",
                  filename: "tokenizer_config.json", localName: "\(embedTokenizer)/tokenizer_config.json",
                  bytes: 9_706, sha256: "253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
    ]

    /// Core ML packages compiled on the phone after download: (package folder, compiled folder).
    static let packages = [(d1Package, d1Compiled), (embedPackage, embedCompiled)]

    static var downloadable: [ModelFile] { [system2] + d1 + embed }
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
    /// A Core ML package's files count as ready once the package has been compiled (the package is then deleted).
    static func isReady(_ file: ModelFile) -> Bool {
        for (package, compiled) in packages where file.localURL.path.contains("/\(package)/") {
            if FileManager.default.fileExists(atPath: directory.appending(path: compiled).path) { return true }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.localURL.path)[.size] as? Int64) ?? nil
        return size == file.bytes
    }

    static var allReady: Bool { downloadable.allSatisfy(isReady) }

    /// Removes files in the models folder that no current model owns (models Moryx no longer uses).
    static func removeUnknownFiles() {
        // Top-level names only: a model kept in a folder (a package or tokenizer) keeps its whole folder.
        let top = { (url: URL) in String(url.path.dropFirst(directory.path.count + 1).split(separator: "/")[0]) }
        let known = Set(downloadable.flatMap { [$0.localURL, $0.partialURL, $0.resumeURL].map(top) } + packages.map(\.1))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where !known.contains(name) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    /// The compiled model for a downloaded package, compiling it once; the package is then deleted to save space.
    static func compiledModel(package: String, compiled: String) async throws -> URL {
        let compiledURL = directory.appending(path: compiled, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: compiledURL.path) { return compiledURL }
        let packageURL = directory.appending(path: package, directoryHint: .isDirectory)
        let temp = try await MLModel.compileModel(at: packageURL)
        try FileManager.default.moveItem(at: temp, to: compiledURL)
        try? FileManager.default.removeItem(at: packageURL)
        return compiledURL
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
