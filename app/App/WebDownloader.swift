import Core
import Foundation
import Synchronization

/// Fetches a file from the network. The only real `FileDownloader`: `AppEnvironment` makes it, for
/// an ordinary launch and for no other.
struct WebDownloader: FileDownloader {
    func download(
        _ address: URL, to file: URL, from hosts: Set<String>, limit: Int64, progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        guard Fetch.isAllowed(address, hosts) else { throw InstallProblem("The address is not a secure one of the maker’s.") }
        // Nothing is kept between downloads: no cookies, no cache.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 60
        let fetch = Fetch(file: file, hosts: hosts, limit: limit, progress: progress)
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: address)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                fetch.begin(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

private final class Fetch: NSObject, URLSessionDownloadDelegate, Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, any Error>?
        var problem: (any Error)?
        var isSaved = false
    }

    private let file: URL
    private let hosts: Set<String>
    private let limit: Int64
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let state = Mutex(State())

    init(file: URL, hosts: Set<String>, limit: Int64, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        (self.file, self.hosts, self.limit, self.progress) = (file, hosts, limit, progress)
    }

    static func isAllowed(_ address: URL, _ hosts: Set<String>) -> Bool {
        address.scheme == "https" && address.host().map(hosts.contains) == true && address.user() == nil
    }

    func begin(_ continuation: CheckedContinuation<Void, any Error>) { state.withLock { $0.continuation = continuation } }

    private func refuse(_ message: String, _ task: URLSessionTask) {
        state.withLock { $0.problem = InstallProblem(message) }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        guard let address = request.url, Self.isAllowed(address, hosts) else {
            refuse("The download led on to an address that is not one of the maker’s.", task)
            return nil
        }
        return request
    }

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData new: Int64, totalBytesWritten received: Int64, totalBytesExpectedToWrite total: Int64) {
        guard received <= limit, total <= limit else { return refuse("The file is larger than it should be.", task) }
        progress(received, total > 0 ? total : nil)
    }

    /// The system deletes its own copy when this returns.
    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return state.withLock { $0.problem = $0.problem ?? InstallProblem("The maker’s server did not send the file (it answered \(status)).") } }
        do {
            try FileManager.default.moveItem(at: location, to: file)
            state.withLock { $0.isSaved = true }
        } catch {
            state.withLock { $0.problem = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = state.withLock { state in
            defer { state.continuation = nil }
            let result: Result<Void, any Error> = if let problem = state.problem { .failure(problem) }
                else if let error { .failure((error as? URLError)?.code == .cancelled ? CancellationError() : error) }
                else if state.isSaved { .success(()) }
                else { .failure(InstallProblem("The download did not finish.")) }
            return (state.continuation, result)
        }
        continuation?.resume(with: result)
    }
}
