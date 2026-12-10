import CryptoKit
import Foundation
import Network
import Observation
import UIKit
import os

nonisolated private let log = Logger(subsystem: "com.johnyvu.moryx", category: "download")

// MARK: - Tunables
private nonisolated enum Tunables {
    static let sessionIdentifier = "com.johnyvu.moryx.models"
    /// Free space to keep on top of the download, so the phone isn't left full.
    static let spareBytes: Int64 = 1_000_000_000
    /// Read size while checking a file's SHA-256.
    static let hashChunkBytes = 8 * 1024 * 1024
    static let corruptedMessage = "Download was corrupted — try again"
    /// After the app was swiped away, wait this long for every file to report in, then resume them together.
    static let restartDelay: Double = 0.5
    /// A file that fails its SHA-256 check downloads again by itself this many times before the error shows.
    static let corruptRetries = 2
}

/// Downloads Moryx's brain (System 2 and d1, System 1) in a background URLSession.
/// Survives the app being killed, resumes after network loss, and a file only appears where the
/// loader looks once its size and SHA-256 match.
@MainActor
@Observable
final class ModelDownloader {
    static let shared = ModelDownloader()

    enum State: Equatable {
        case idle
        case needsSpace(bytes: Int64)
        case downloading(fraction: Double)
        case verifying
        case failed(String)
        case done
    }

    private(set) var state: State = ModelStore.allReady ? .done : .idle
    /// Bytes received across all files / total bytes. Kept while paused so the bar doesn't jump back.
    private(set) var fraction: Double = 0
    /// True on a metered connection (cellular or hotspot).
    private(set) var isOnCellular = false
    /// False with no connection at all (e.g. airplane mode). The download waits and picks up when it returns.
    private(set) var isOnline = true

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var received: [String: Int64] = [:]
    @ObservationIgnored private var pausing = false
    @ObservationIgnored private var restartPending = false
    @ObservationIgnored private var verifying: Set<String> = []
    /// True between `start()` asking for the running tasks and creating the missing ones, so a second
    /// `start()` (double tap, reconnect + restart) can't create a duplicate task for the same file.
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var corruptCount: [String: Int] = [:]
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private let delegate = DownloadDelegate()

    private init() {
        pathMonitor.pathUpdateHandler = { path in
            let expensive = path.isExpensive
            let online = path.status == .satisfied
            Task { @MainActor in
                let shared = ModelDownloader.shared
                shared.isOnCellular = expensive
                let cameBack = online && !shared.isOnline
                shared.isOnline = online
                if cameBack { shared.resumeAfterReconnect() }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
        for file in ModelStore.downloadable where ModelStore.isReady(file) { received[file.id] = file.bytes }
        updateFraction()
    }

    var isActive: Bool {
        switch state {
        case .downloading, .verifying: true
        default: false
        }
    }

    // MARK: Control

    func start() {
        let missing = ModelStore.downloadable.filter { !ModelStore.isReady($0) }
        guard !missing.isEmpty else { state = .done; return }

        let remaining = missing.reduce(Int64(0)) { $0 + $1.bytes - (received[$1.id] ?? 0) }
        let available = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? 0
        if available < remaining + Tunables.spareBytes {
            state = .needsSpace(bytes: remaining + Tunables.spareBytes - available)
            return
        }

        guard !starting else { return }
        starting = true
        pausing = false
        let session = ensureSession()
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                let shared = ModelDownloader.shared
                for file in missing where !running.contains(file.id) {
                    let task: URLSessionDownloadTask
                    if let data = try? Data(contentsOf: file.resumeURL) {
                        try? FileManager.default.removeItem(at: file.resumeURL)
                        task = session.downloadTask(withResumeData: data)
                    } else {
                        task = session.downloadTask(with: file.remoteURL)
                    }
                    task.taskDescription = file.id
                    task.resume()
                }
                shared.starting = false
                shared.state = .downloading(fraction: shared.fraction)
            }
        }
    }

    func pause() {
        pausing = true
        session?.getAllTasks { tasks in
            for case let task as URLSessionDownloadTask in tasks {
                guard let file = ModelStore.downloadable.first(where: { $0.id == task.taskDescription }) else { continue }
                task.cancel { data in try? data?.write(to: file.resumeURL) }
            }
        }
        state = .idle
    }

    /// At launch (and when iOS relaunches the app for the session): reconnect to downloads still running.
    func reattach() {
        removeOrphanedTempFiles()
        ModelStore.removeUnknownFiles()
        let session = ensureSession()
        session.getAllTasks { tasks in
            let progress = tasks.compactMap { task in task.taskDescription.map { ($0, task.countOfBytesReceived) } }
            Task { @MainActor in
                let shared = ModelDownloader.shared
                for (id, bytes) in progress { shared.received[id] = bytes }
                shared.updateFraction()
                if ModelStore.allReady { shared.state = .done }
                else if !progress.isEmpty { shared.state = .downloading(fraction: shared.fraction) }
                shared.verifyLeftoverPartials(running: Set(progress.map(\.0)))
            }
        }
    }

    /// A download that finished but whose check never completed (the app was closed mid-check):
    /// check it now instead of downloading it again.
    private func verifyLeftoverPartials(running: Set<String>) {
        for file in ModelStore.downloadable where !ModelStore.isReady(file) {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.partialURL.path)[.size] as? Int64) ?? nil
            log.info("leftover \(file.id): partial \(size ?? -1) running \(running.contains(file.id))")
            if size == file.bytes {
                if running.contains(file.id) {
                    // A fresh copy started downloading after the crash; the finished one wins.
                    session?.getAllTasks { tasks in tasks.filter { $0.taskDescription == file.id }.forEach { $0.cancel() } }
                    try? FileManager.default.removeItem(at: file.resumeURL)
                }
                received[file.id] = file.bytes
                updateFraction()
                finished(id: file.id)
            } else if size != nil, !running.contains(file.id) {
                log.info("removing short partial \(file.id)")
                try? FileManager.default.removeItem(at: file.partialURL)
            }
        }
    }

    /// Finished downloads that iOS handed over while the app was dying are left in tmp/ (gigabytes each).
    /// Delivered files are always moved out right away, so any left at launch are orphans.
    private func removeOrphanedTempFiles() {
        let tmp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        for name in names where name.hasPrefix("CFNetworkDownload_") && name.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: tmp.appending(path: name))
        }
    }

    /// Debug: remove every downloaded model and start over.
    func deleteAll() {
        pause()
        ModelStore.deleteAll()
        received = [:]
        fraction = 0
        state = .idle
    }

    // MARK: Session events (main queue)

    /// A file is being checked: a second copy that finishes now must not replace the one being hashed.
    fileprivate func isVerifying(_ id: String) -> Bool { verifying.contains(id) }

    fileprivate func wrote(id: String, total: Int64) {
        received[id] = total
        updateFraction()
        // A failure stays on screen until the user retries; another file's progress mustn't hide it.
        if case .failed = state { return }
        if !pausing, state != .verifying { state = .downloading(fraction: fraction) }
    }

    fileprivate func finished(id: String) {
        guard let file = ModelStore.downloadable.first(where: { $0.id == id }) else { return }
        log.info("finished \(id), verifying")
        guard !verifying.contains(id) else { return }
        verifying.insert(id)
        if case .failed = state {} else { state = .verifying } // keep another file's failure visible
        // Checking 5 GB takes a while; ask iOS for time in case the app is in the background.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Verify \(id)")
        Task.detached(priority: .utility) {
            let hash = try? Self.sha256(of: file.partialURL)
            let ok = hash == file.sha256
            log.info("verify \(file.id): \(ok ? "ok" : "MISMATCH \(hash ?? "read failed")")")
            await MainActor.run {
                ModelDownloader.shared.verifying.remove(file.id)
                UIApplication.shared.endBackgroundTask(background)
            }
            if ok {
                try? FileManager.default.removeItem(at: file.localURL)
                try? FileManager.default.moveItem(at: file.partialURL, to: file.localURL)
            } else {
                try? FileManager.default.removeItem(at: file.partialURL)
            }
            await MainActor.run {
                let shared = ModelDownloader.shared
                if !ok {
                    shared.received[file.id] = 0
                    shared.updateFraction()
                    let tries = shared.corruptCount[file.id, default: 0] + 1
                    shared.corruptCount[file.id] = tries
                    if tries <= Tunables.corruptRetries {
                        shared.start() // download it again
                    } else {
                        shared.state = .failed(Tunables.corruptedMessage)
                    }
                } else if ModelStore.allReady {
                    shared.state = .done
                    BrainEngine.shared.prepareAfterDownload()
                } else if shared.state == .verifying {
                    shared.state = .downloading(fraction: shared.fraction)
                }
            }
        }
    }

    fileprivate func failed(id: String, error: Error) {
        let info = (error as NSError).userInfo
        log.info("error \(id): \(error.localizedDescription) reason \(String(describing: info[NSURLErrorBackgroundTaskCancelledReasonKey]))")
        // Keep resume data from every failure, cancellations included (swiping the app away cancels the
        // download but still hands over resume data when the session reconnects).
        if let file = ModelStore.downloadable.first(where: { $0.id == id }),
           let data = info[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: file.resumeURL)
            if let bytes = Self.resumeBytes(data) {
                received[id] = bytes
                updateFraction()
            }
        }
        guard !pausing else { return }
        let reason = info[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int
        if reason == NSURLErrorCancelledReasonUserForceQuitApplication {
            // The app was swiped away mid-download: carry on from where it stopped.
            scheduleRestart()
            return
        }
        guard (error as? URLError)?.code != .cancelled else { return }
        state = .failed(error.localizedDescription)
    }

    /// The connection came back: restart a download the network stopped (never one the user paused).
    fileprivate func resumeAfterReconnect() {
        guard !pausing, !ModelStore.allReady else { return }
        switch state {
        case .downloading, .failed: start()
        default: break
        }
    }

    /// Several files report their force-quit cancellation back to back; restart them all once.
    private func scheduleRestart() {
        guard !restartPending else { return }
        restartPending = true
        Task {
            try? await Task.sleep(for: .seconds(Tunables.restartDelay))
            restartPending = false
            start()
        }
    }

    /// Bytes already downloaded according to a resume-data blob.
    private static func resumeBytes(_ data: Data) -> Int64? {
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return (plist?["NSURLSessionResumeBytesReceived"] as? NSNumber)?.int64Value
    }

    // MARK: Helpers

    private func ensureSession() -> URLSession {
        if let session { return session }
        let config = URLSessionConfiguration.background(withIdentifier: Tunables.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: .main)
        self.session = session
        return session
    }

    private func updateFraction() {
        let done = ModelStore.downloadable.reduce(Int64(0)) { $0 + min(received[$1.id] ?? 0, $1.bytes) }
        fraction = Double(done) / Double(ModelStore.totalBytes)
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // Each chunk is freed right away; without the pool, iOS keeps every chunk until the
            // whole 5 GB file is read and kills the app for memory.
            let more = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: Tunables.hashChunkBytes), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// URLSession delegate. Callbacks arrive on the main queue (see `ensureSession`).
private nonisolated final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        MainActor.assumeIsolated { ModelDownloader.shared.wrote(id: id, total: totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription,
              let file = ModelStore.downloadable.first(where: { $0.id == id }) else { return }
        // A duplicate copy finishing while the first is being checked: drop it (the temp file goes away
        // when this returns), so only the hashed file can ever be moved where the loader looks.
        if MainActor.assumeIsolated({ ModelDownloader.shared.isVerifying(id) }) { return }
        // The temp file is deleted when this returns, so move it now.
        try? FileManager.default.removeItem(at: file.partialURL)
        do {
            try FileManager.default.createDirectory(at: file.partialURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: file.partialURL)
        } catch {
            MainActor.assumeIsolated { ModelDownloader.shared.failed(id: id, error: error) }
            return
        }
        MainActor.assumeIsolated { ModelDownloader.shared.finished(id: id) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let id = task.taskDescription else { return }
        MainActor.assumeIsolated { ModelDownloader.shared.failed(id: id, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            AppDelegate.backgroundCompletion?()
            AppDelegate.backgroundCompletion = nil
        }
    }
}
