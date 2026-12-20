import CryptoKit
import Foundation
import FlurryCore
import FlurryUpdate

// `flurry-sync update check|fetch`: the only network code the updater has. It sends a plain GET
// with the user agent `Flurry` and nothing else: no identifier, no version, no query string.
// What it receives is untrusted: the manifest is validated field by field, the package is held to
// the size and SHA-256 the manifest names, and nothing from it is ever executed.

/// Collects a response up to a limit, hashing as it goes. Redirects are refused.
final class CappedDownload: NSObject, URLSessionDataDelegate {
    private let limit: Int
    private let destination: URL?
    private var handle: FileHandle?
    private var hasher = SHA256()
    private(set) var data = Data()
    private(set) var received = 0
    private(set) var status = 0
    private(set) var failure: String?
    private let done = DispatchSemaphore(value: 0)

    init(limit: Int, destination: URL?) {
        self.limit = limit
        self.destination = destination
    }

    var sha256: String { hasher.finalize().map { String(format: "%02x", $0) }.joined() }

    func run(_ url: URL, timeout: TimeInterval) -> String? {
        if let destination {
            FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
            handle = try? FileHandle(forWritingTo: destination)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Flurry"]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue("Flurry", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request).resume()
        done.wait()
        session.finishTasksAndInvalidate()
        try? handle?.close()
        return failure
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            failure = "The server answered \(status)."
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(limit) {
            failure = "The server announced \(response.expectedContentLength) bytes, more than the \(limit) allowed."
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        received += chunk.count
        guard received <= limit else {
            failure = "The download went past the \(limit) bytes allowed; stopped."
            dataTask.cancel()
            return
        }
        hasher.update(data: chunk)
        if let handle { handle.write(chunk) } else { data.append(chunk) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, failure == nil { failure = "Could not reach the update server: \(error.localizedDescription)" }
        done.signal()
    }
}

enum UpdateFetch {
    /// `FLURRY_UPDATE_BASE` (tests) or the public service. https only, except 127.0.0.1 and localhost.
    static func base() throws -> String {
        let text = ProcessInfo.processInfo.environment["FLURRY_UPDATE_BASE"].flatMap { $0.isEmpty ? nil : $0 } ?? Boards.publicAddress
        do { return try Boards.serverAddress(text) } catch let error as BoardsError { throw SyncError(message: error.description) }
    }

    static func check() throws {
        let paths = UpdatePaths.current
        guard let url = URL(string: try base() + "/download/latest.json") else { throw SyncError(message: "Bad update address.") }
        let download = CappedDownload(limit: UpdateManifest.maxBytes, destination: nil)
        if let failure = download.run(url, timeout: 30) { throw SyncError(message: failure) }
        let manifest: UpdateManifest
        do { manifest = try UpdateManifest.parse(download.data) } catch { throw SyncError(message: "\(error)") }
        let available = AvailableUpdate(manifest: manifest, checkedAt: Date())
        try UpdateFiles.saveAvailable(available, paths)
        try UpdateFiles.updateState(paths) {
            $0.lastCheck = available.checkedAt
            $0.availableVersion = manifest.version
        }
        var object = manifest.jsonObject
        object["checked_at"] = ISO8601DateFormatter().string(from: available.checkedAt)
        print(String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    }

    static func fetch() throws {
        let paths = UpdatePaths.current
        guard let available = UpdateFiles.loadAvailable(paths) else {
            throw SyncError(message: "There is no checked update. Run `flurry-sync update check` first.")
        }
        let manifest = available.manifest
        let folder = paths.staged(manifest.version)
        let manager = FileManager.default
        func fail(_ message: String) -> SyncError {
            try? manager.removeItem(at: folder)
            return SyncError(message: "Update \(manifest.version) refused: \(message) The download was deleted.")
        }
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let url = URL(string: try base() + manifest.path) else { throw fail("bad address.") }
        let zip = folder.appendingPathComponent("Flurry.zip")
        let download = CappedDownload(limit: manifest.size, destination: zip)
        if let failure = download.run(url, timeout: 600) { throw fail(failure) }
        guard download.received == manifest.size else { throw fail("it was \(download.received) bytes, the manifest says \(manifest.size).") }
        guard download.sha256 == manifest.sha256 else { throw fail("its SHA-256 is \(download.sha256), not the \(manifest.sha256) the manifest names.") }

        let extracted = folder.appendingPathComponent("extracted", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, extracted.path]
        let errors = Pipe()
        ditto.standardError = errors
        ditto.standardOutput = FileHandle.nullDevice
        do { try ditto.run() } catch { throw fail("could not start ditto: \(error.localizedDescription)") }
        _ = errors.fileHandleForReading.readDataToEndOfFile()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw fail("the zip could not be unpacked.") }
        let top = (try? manager.contentsOfDirectory(atPath: extracted.path)) ?? []
        guard top == ["Flurry.app"] else { throw fail("the zip must hold exactly one Flurry.app at its top, not \(top.prefix(5)).") }
        do {
            try manager.moveItem(at: extracted.appendingPathComponent("Flurry.app"), to: folder.appendingPathComponent("Flurry.app"))
            try manager.removeItem(at: extracted)
            try manager.removeItem(at: zip)
        } catch { throw fail("could not stage the app: \(error.localizedDescription)") }
        print("Staged \(manifest.version) at \(folder.appendingPathComponent("Flurry.app").path)")
    }
}
