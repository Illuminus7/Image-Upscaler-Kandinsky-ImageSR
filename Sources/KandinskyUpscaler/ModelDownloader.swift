import CryptoKit
import Darwin
import Foundation

/// What a download reports while it runs.
enum DownloadEvent: Sendable {
    case progress(Double)
    case verifying(Double)
}

/// Downloads one model file over four connections at once, into a single file.
///
/// - The only file written is `<name>.download`, next to the final file. It is created at full
///   size and each connection writes its own byte range into it, so there are no part files and
///   no joining copy: the disk needs room for the file once, not twice.
/// - How far each range got is stored in an extended attribute of that same file, not in a file
///   of its own. Cancel or quit keeps it, and the next download resumes every range. The attribute
///   also records the file's hash, so a newer upload on Hugging Face is never mixed with an older one.
/// - When all ranges are in, the file is checked against Hugging Face's SHA-256, then renamed to
///   `<name>`.
enum ModelDownloader {
    static let partCount = 4

    static func download(_ file: ModelFile,
                         into folder: URL,
                         events: @escaping @Sendable (DownloadEvent) -> Void) async throws {
        let fm = FileManager.default
        let finalURL = file.localURL(in: folder)
        if file.isPresent(in: folder) { return }
        try fm.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let info = try await ProbeRequest.run(url: file.remoteURL)
        try Task.checkCancellation()
        let linked = await LinkedMetadata.fetch(url: file.remoteURL)
        // The hash Hugging Face reports now, or the one this app shipped with for the same size.
        let expectedSHA = linked?.sha256 ?? (info.total == file.knownSize ? file.knownSHA256 : nil)

        let partial = finalURL.appendingPathExtension("download")
        let count = info.ranges ? partCount : 1
        var state = ResumeState.read(from: partial)
        let usable = info.ranges && state != nil && state!.total == info.total
            && state!.sha256 == (expectedSHA ?? "") && state!.received.count == count
            && fileSize(partial) == info.total
        if !usable {
            try? fm.removeItem(at: partial)
            state = ResumeState(total: info.total, sha256: expectedSHA ?? "", received: Array(repeating: 0, count: count))
        }
        try checkFreeSpace(in: partial.deletingLastPathComponent(), stillNeeded: info.total - state!.received.reduce(0, +))
        if !usable {
            guard fm.createFile(atPath: partial.path, contents: nil) else {
                throw AppError("Could not create \(partial.lastPathComponent) in the models folder.")
            }
            // Full size up front (sparse on APFS until written).
            let handle = try FileHandle(forWritingTo: partial)
            try handle.truncate(atOffset: UInt64(info.total))
            try handle.close()
            try state!.write(to: partial)
        }

        let transfer = ParallelTransfer(remote: file.remoteURL, fileURL: partial, state: state!,
                                        ranges: info.ranges, progress: { events(.progress($0)) })
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                transfer.start { continuation.resume(with: $0) }
            }
        } onCancel: {
            transfer.cancel()
        }

        // Every range is in. Checking is local and short, so it is not interrupted.
        if let expectedSHA {
            let actual = try sha256(of: partial, total: info.total) { events(.verifying($0)) }
            guard actual == expectedSHA else {
                // The data itself is bad, so resuming from it would fail again.
                try? fm.removeItem(at: partial)
                throw AppError("\(file.name) failed its checksum and was deleted. Download it again.")
            }
        }
        ResumeState.remove(from: partial)
        try? fm.removeItem(at: finalURL)
        try fm.moveItem(at: partial, to: finalURL)
    }

    /// The file's size on disk (its logical length), or -1.
    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 ?? -1
    }

    private static func checkFreeSpace(in directory: URL, stillNeeded: Int64) throws {
        let needed = stillNeeded + 200_000_000
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available < needed {
            throw AppError(String(format: "Not enough free space in the models folder: %.1f GB needed, %.1f GB free.",
                                  Double(needed) / 1e9, Double(available) / 1e9))
        }
    }

    private static func sha256(of url: URL, total: Int64, progress: (Double) -> Void) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var done: Int64 = 0
        var lastReport = Date.distantPast
        while let chunk = try handle.read(upToCount: 16 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            done += Int64(chunk.count)
            if Date().timeIntervalSince(lastReport) > 0.2 {
                lastReport = Date()
                progress(min(1, Double(done) / Double(max(total, 1))))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Resume state (an extended attribute of the .download file)

private struct ResumeState: Codable {
    let total: Int64
    let sha256: String
    var received: [Int64]

    private static let attribute = "com.illuminus7.KandinskyUpscaler.resume"

    static func read(from url: URL) -> ResumeState? {
        let size = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, size, 0, 0) }
        guard read == size else { return nil }
        return try? JSONDecoder().decode(ResumeState.self, from: data)
    }

    func write(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        let result = data.withUnsafeBytes { setxattr(url.path, Self.attribute, $0.baseAddress, data.count, 0, 0) }
        guard result == 0 else {
            throw AppError("The models folder does not keep download progress (extended attributes are not supported there).")
        }
    }

    static func remove(from url: URL) {
        removexattr(url.path, attribute, 0)
    }
}

/// Hugging Face reports a file's size and SHA-256 on the redirect it answers with.
/// The redirect is not followed, so this reads headers only.
private enum LinkedMetadata {
    static func fetch(url: URL) async -> (size: Int64?, sha256: String)? {
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: ModelSession.configuration(), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              let etag = http.value(forHTTPHeaderField: "X-Linked-ETag") else { return nil }
        let sha = etag.trimmingCharacters(in: CharacterSet(charactersIn: "\" W/")).lowercased()
        guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else { return nil }
        return (Int64(http.value(forHTTPHeaderField: "X-Linked-Size") ?? ""), sha)
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

// MARK: - Probe

/// Reads the file size and whether the server accepts byte ranges, from a one-byte request.
/// The body is cancelled as soon as the headers arrive, so no file data is read here.
private enum ProbeRequest {
    static func run(url: URL) async throws -> (total: Int64, ranges: Bool) {
        let delegate = ProbeDelegate()
        let session = URLSession(configuration: ModelSession.configuration(), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let http: HTTPURLResponse = try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            session.dataTask(with: request).resume()
        }

        switch http.statusCode {
        case 206:
            guard let total = ContentRange.total(from: http.value(forHTTPHeaderField: "Content-Range")) else {
                throw AppError("The server did not report the size of the model file.")
            }
            return (total, true)
        case 200..<300:
            guard let length = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? ""), length > 0 else {
                throw AppError("The server did not report the size of the model file.")
            }
            return (length, false)
        default:
            throw AppError("The model download failed (HTTP \(http.statusCode)).")
        }
    }
}

private final class ProbeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var answered = false

    private func answer(_ result: Result<HTTPURLResponse, Error>) {
        guard !answered, let continuation else { return }
        answered = true
        self.continuation = nil
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(.cancel)
        if let http = response as? HTTPURLResponse {
            answer(.success(http))
        } else {
            answer(.failure(AppError("The server sent an unexpected response.")))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            answer(.failure(error))
        }
    }
}

// MARK: - Parallel transfer

/// Runs one data task per byte range, all writing into the same file at their own offsets.
/// All state is touched only on one serial queue.
private final class ParallelTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Part {
        let start: Int64
        let end: Int64
        var received: Int64
        var attempts = 0

        var length: Int64 { end - start + 1 }
        var isComplete: Bool { received >= length }
    }

    private static let maxAttempts = 6

    private let remote: URL
    private let fileURL: URL
    private var state: ResumeState
    private let ranges: Bool
    private let progress: @Sendable (Double) -> Void

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private var session: URLSession?
    private var handle: FileHandle?
    private var parts: [Part] = []
    private var taskToPart: [Int: Int] = [:]
    private var completion: ((Result<Void, Error>) -> Void)?
    private var cancelled = false
    private var lastReport = Date.distantPast
    private var lastSave = Date()

    init(remote: URL, fileURL: URL, state: ResumeState, ranges: Bool, progress: @escaping @Sendable (Double) -> Void) {
        self.remote = remote
        self.fileURL = fileURL
        self.state = state
        self.ranges = ranges
        self.progress = progress
        super.init()

        // Equal byte ranges, one per connection. Without range support the whole file is one
        // range, which cannot resume.
        let count = state.received.count
        let size = state.total / Int64(count)
        for index in 0..<count {
            let start = Int64(index) * size
            let end = index == count - 1 ? state.total - 1 : start + size - 1
            let received = ranges ? min(state.received[index], end - start + 1) : 0
            parts.append(Part(start: start, end: end, received: received))
        }
    }

    func start(completion: @escaping (Result<Void, Error>) -> Void) {
        queue.addOperation { [self] in
            self.completion = completion
            if self.cancelled {
                self.finish(.failure(CancellationError()))
                return
            }
            do {
                self.handle = try FileHandle(forWritingTo: self.fileURL)
            } catch {
                self.finish(.failure(error))
                return
            }
            let config = ModelSession.configuration()
            config.httpMaximumConnectionsPerHost = max(4, self.parts.count)
            self.session = URLSession(configuration: config, delegate: self, delegateQueue: self.queue)

            if self.parts.allSatisfy({ $0.isComplete }) {
                self.finish(.success(()))
                return
            }
            for index in self.parts.indices where !self.parts[index].isComplete {
                self.launch(index)
            }
        }
    }

    func cancel() {
        queue.addOperation { [self] in
            guard !self.cancelled else { return }
            self.cancelled = true
            self.finish(.failure(CancellationError()))
        }
    }

    // MARK: Queue only

    private func launch(_ index: Int) {
        guard let session else { return }
        var request = URLRequest(url: remote, timeoutInterval: 60)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if ranges {
            let from = parts[index].start + parts[index].received
            request.setValue("bytes=\(from)-\(parts[index].end)", forHTTPHeaderField: "Range")
        }
        let task = session.dataTask(with: request)
        taskToPart[task.taskIdentifier] = index
        task.resume()
    }

    /// Records how far each range got. Only bytes already written are counted, so a resume
    /// never skips data; at worst it fetches a little again.
    private func saveState(force: Bool = false) {
        guard ranges, force || Date().timeIntervalSince(lastSave) > 2 else { return }
        lastSave = Date()
        state.received = parts.map(\.received)
        try? state.write(to: fileURL)
    }

    private func reportProgress(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) > 0.2 else { return }
        lastReport = now
        let done = parts.reduce(Int64(0)) { $0 + $1.received }
        progress(min(1, Double(done) / Double(state.total)))
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let completion else { return }
        self.completion = nil
        session?.invalidateAndCancel()
        session = nil
        taskToPart.removeAll()
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        saveState(force: true)
        if case .success = result {
            reportProgress(force: true)
        }
        completion(result)
    }

    // MARK: URLSessionDataDelegate (queue)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let index = taskToPart[dataTask.taskIdentifier], let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let expected = ranges ? 206 : 200
        guard http.statusCode == expected else {
            completionHandler(.cancel)
            finish(.failure(AppError("The model download failed (HTTP \(http.statusCode)).")))
            return
        }
        if ranges {
            let from = parts[index].start + parts[index].received
            guard ContentRange.start(from: http.value(forHTTPHeaderField: "Content-Range")) == from else {
                completionHandler(.cancel)
                finish(.failure(AppError("The server returned an unexpected byte range.")))
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let index = taskToPart[dataTask.taskIdentifier], let handle else { return }
        let remaining = parts[index].length - parts[index].received
        let count = Int(min(Int64(data.count), remaining))
        guard count > 0 else { return }
        do {
            try handle.seek(toOffset: UInt64(parts[index].start + parts[index].received))
            try handle.write(contentsOf: data.prefix(count))
        } catch {
            finish(.failure(AppError("Could not write the model file: \(error.localizedDescription)")))
            return
        }
        parts[index].received += Int64(count)
        parts[index].attempts = 0
        reportProgress()
        saveState()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let index = taskToPart.removeValue(forKey: task.taskIdentifier) else { return }
        guard !cancelled, completion != nil else { return }

        if parts[index].isComplete {
            if parts.allSatisfy({ $0.isComplete }) {
                finish(.success(()))
            }
            return
        }

        // The connection ended early. Resume this range from where it stopped.
        parts[index].attempts += 1
        if parts[index].attempts > Self.maxAttempts {
            finish(.failure(AppError("The download failed: \(error?.localizedDescription ?? "the connection ended early")")))
            return
        }
        if !ranges {
            // Without range support the file starts again from the beginning.
            parts[index].received = 0
        }
        let delay = min(0.5 * pow(2.0, Double(parts[index].attempts - 1)), 8)
        queue.addOperation(afterDelay: delay) { [weak self] in
            guard let self, !self.cancelled, self.completion != nil else { return }
            self.launch(index)
        }
    }
}

private extension OperationQueue {
    /// Adds an operation to run on this queue after a delay.
    func addOperation(afterDelay delay: TimeInterval, _ block: @escaping @Sendable () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            self.addOperation(block)
        }
    }
}

// MARK: - Helpers

private enum ModelSession {
    /// Ephemeral: nothing is cached or stored by URLSession.
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 8
        return config
    }
}

private enum ContentRange {
    /// "bytes 0-0/127759464" → 127759464
    static func total(from header: String?) -> Int64? {
        guard let header, let slash = header.lastIndex(of: "/") else { return nil }
        return Int64(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }

    /// "bytes 100-199/1000" → 100
    static func start(from header: String?) -> Int64? {
        guard let header else { return nil }
        let afterUnit = header.drop(while: { !$0.isNumber })
        return Int64(afterUnit.prefix(while: { $0.isNumber }))
    }
}
