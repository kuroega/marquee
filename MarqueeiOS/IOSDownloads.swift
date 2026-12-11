import Combine
import CryptoKit
import Foundation
import UIKit

/// The account a download belongs to: one AList server and user.
struct DownloadAccount: Codable, Hashable, Sendable {
    let baseURL: String
    let username: String

    init(baseURL: String, username: String) {
        self.baseURL = baseURL
        self.username = username
    }

    init(_ connection: StoredConnection) {
        self.init(baseURL: connection.baseURL.absoluteString, username: connection.username)
    }
}

/// A video kept on this device for offline playback, with the subtitle files
/// named after it.
struct DownloadItem: Codable, Identifiable, Equatable, Sendable {
    enum State: Codable, Equatable, Sendable {
        case downloading
        case paused
        case failed(message: String)
        case finished
    }

    /// A subtitle file saved next to the video.
    struct Subtitle: Codable, Equatable, Sendable {
        let virtualPath: String
        let fileName: String
    }

    let id: String
    let account: DownloadAccount
    let virtualPath: String
    let name: String
    var expectedBytes: Int64
    var receivedBytes: Int64
    var state: State
    let addedAt: Date
    var finishedAt: Date?
    var subtitles: [Subtitle] = []

    var folder: String { AListPath.parent(of: virtualPath) }
    var isFinished: Bool { state == .finished }
    var fraction: Double {
        guard expectedBytes > 0 else { return 0 }
        return min(1, Double(receivedBytes) / Double(expectedBytes))
    }

    var object: AListObject {
        AListObject(virtualPath: virtualPath, name: name, size: expectedBytes, isDirectory: false, type: AListFileType.video.rawValue)
    }
}

enum DownloadError: LocalizedError, Equatable {
    case notSignedIn
    case notEnoughSpace(needed: Int64, available: Int64)
    case server(status: Int)

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            "Connect to your server to download."
        case let .notEnoughSpace(needed, available):
            "Not enough storage: the video needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)), and \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) is free."
        case let .server(status):
            "The server answered with error \(status)."
        }
    }
}

/// Downloads videos with a background `URLSession`, so they keep going while
/// the app is suspended, and keeps them under Application Support (out of
/// backups) with a JSON index. The player asks it for local copies through
/// `LocalMediaProviding`.
@MainActor
final class DownloadStore: NSObject, ObservableObject {
    static let shared = DownloadStore()
    static let sessionIdentifier = "com.marquee.ios.downloads"
    static let cellularKey = "com.marquee.ios.downloads.cellular"

    /// Every account's downloads, newest first.
    @Published private(set) var items: [DownloadItem] = []
    /// The account whose downloads the app shows: the signed-in one, or the
    /// remembered one while offline.
    @Published var account: DownloadAccount?
    /// A failure to report, such as too little free space.
    @Published var lastError: String?
    @Published var allowsCellular: Bool {
        didSet { defaults.set(allowsCellular, forKey: Self.cellularKey) }
    }

    /// The signed-in server, to resolve a file's download URL and list its folder.
    var activeAPI: () -> (any AListAPI)? = { nil }
    /// Handed over by the system when it relaunches the app for finished
    /// background transfers; called once their events are delivered.
    var backgroundCompletionHandler: (() -> Void)?

    private let root: URL
    private let defaults: UserDefaults
    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var lastProgressPublish: [String: Date] = [:]

    private override init() {
        defaults = .standard
        allowsCellular = UserDefaults.standard.bool(forKey: Self.cellularKey)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("Downloads", isDirectory: true)
        super.init()
        prepareRoot()
        items = loadIndex()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration, delegate: DownloadSessionDelegate(store: self, root: root), delegateQueue: nil)
        reattachTasks()
    }

    // MARK: Queries

    /// This account's downloads, newest first.
    var visibleItems: [DownloadItem] {
        guard let account else { return [] }
        return items.filter { $0.account == account }
    }

    var hasFinishedItems: Bool { visibleItems.contains(where: \.isFinished) }

    func item(forPath path: String) -> DownloadItem? {
        guard let account else { return nil }
        let id = Self.id(account: account, path: AListPath.normalize(path))
        return items.first { $0.id == id }
    }

    /// Bytes this account's downloads take on disk.
    var usedBytes: Int64 {
        visibleItems.reduce(0) { $0 + ($1.isFinished ? $1.expectedBytes : $1.receivedBytes) }
    }

    var availableBytes: Int64? {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Actions

    /// Starts downloading a video for the signed-in account.
    func download(_ object: AListObject) {
        guard !object.isDirectory, let rawPath = object.virtualPath else { return }
        guard let account, let api = activeAPI() else {
            lastError = DownloadError.notSignedIn.errorDescription
            return
        }
        let path = AListPath.normalize(rawPath)
        let id = Self.id(account: account, path: path)
        if let existing = items.first(where: { $0.id == id }) {
            if case .finished = existing.state { return }
            if case .downloading = existing.state { return }
            resume(existing)
            return
        }
        if let available = availableBytes, object.size > 0, object.size + Self.spaceMargin > available {
            lastError = DownloadError.notEnoughSpace(needed: object.size, available: available).errorDescription
            return
        }
        let item = DownloadItem(
            id: id, account: account, virtualPath: path, name: object.name,
            expectedBytes: object.size, receivedBytes: 0, state: .downloading, addedAt: Date()
        )
        items.insert(item, at: 0)
        saveIndex()
        start(item, api: api)
        downloadSubtitles(for: item, api: api)
    }

    /// Downloads every video directly inside `folder`.
    func downloadVideos(inFolder folder: String) {
        guard let api = activeAPI() else {
            lastError = DownloadError.notSignedIn.errorDescription
            return
        }
        Task {
            do {
                let videos = try await Self.listAll(api: api, folder: folder).filter { !$0.isDirectory && $0.fileType == .video }
                let needed = videos.filter { item(forPath: $0.virtualPath ?? "") == nil }.reduce(Int64(0)) { $0 + $1.size }
                if let available = availableBytes, needed + Self.spaceMargin > available {
                    lastError = DownloadError.notEnoughSpace(needed: needed, available: available).errorDescription
                    return
                }
                for video in videos.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).reversed() {
                    download(video)
                }
            } catch {
                lastError = Self.message(for: error)
            }
        }
    }

    func pause(_ item: DownloadItem) {
        guard case .downloading = item.state else { return }
        update(item.id) { $0.state = .paused }
        guard let task = tasks.removeValue(forKey: item.id) else { return }
        let resumeURL = resumeDataURL(for: item.id)
        try? FileManager.default.createDirectory(at: directory(for: item.id), withIntermediateDirectories: true)
        task.cancel(byProducingResumeData: { data in
            if let data { try? data.write(to: resumeURL, options: .atomic) }
        })
    }

    /// Continues a paused or failed download, from where it stopped when the
    /// server allows it.
    func resume(_ item: DownloadItem) {
        switch item.state {
        case .paused, .failed: break
        case .downloading, .finished: return
        }
        let resumeURL = resumeDataURL(for: item.id)
        if let data = try? Data(contentsOf: resumeURL) {
            try? FileManager.default.removeItem(at: resumeURL)
            update(item.id) { $0.state = .downloading }
            let task = session.downloadTask(withResumeData: data)
            begin(task, for: item)
            return
        }
        guard let api = activeAPI(), item.account == account else {
            lastError = DownloadError.notSignedIn.errorDescription
            return
        }
        update(item.id) { $0.state = .downloading; $0.receivedBytes = 0 }
        start(item, api: api)
    }

    /// Stops a download if it's running and deletes its files.
    func remove(_ item: DownloadItem) {
        tasks.removeValue(forKey: item.id)?.cancel()
        try? FileManager.default.removeItem(at: directory(for: item.id))
        items.removeAll { $0.id == item.id }
        saveIndex()
    }

    func removeAll() {
        visibleItems.forEach(remove)
    }

    // MARK: Transfers

    private static let spaceMargin: Int64 = 200 * 1024 * 1024

    private func start(_ item: DownloadItem, api: any AListAPI) {
        Task {
            do {
                let detail = try await api.get(path: item.virtualPath)
                guard let current = items.first(where: { $0.id == item.id }), current.state == .downloading else { return }
                let url = try PlayableURLValidator.validate(detail.rawURL)
                if detail.size > 0 { update(item.id) { $0.expectedBytes = detail.size } }
                var request = URLRequest(url: url)
                request.allowsCellularAccess = allowsCellular
                begin(session.downloadTask(with: request), for: current)
            } catch {
                fail(id: item.id, message: Self.message(for: error), resumeData: nil)
            }
        }
    }

    private func begin(_ task: URLSessionDownloadTask, for item: DownloadItem) {
        task.taskDescription = DownloadSessionDelegate.describe(id: item.id, fileName: item.name)
        if item.expectedBytes > 0 { task.countOfBytesClientExpectsToReceive = item.expectedBytes }
        tasks[item.id] = task
        task.resume()
    }

    /// Saves the subtitles named after the video ("Show.S01E01.en.srt" for
    /// "Show.S01E01.mkv") next to it. They're small, so they come over the
    /// foreground session; a failure just leaves them out.
    private func downloadSubtitles(for item: DownloadItem, api: any AListAPI) {
        let directory = directory(for: item.id)
        Task {
            guard let siblings = try? await Self.listAll(api: api, folder: item.folder) else { return }
            let base = (item.name as NSString).deletingPathExtension.lowercased()
            var saved: [DownloadItem.Subtitle] = []
            for sibling in siblings where !sibling.isDirectory {
                let name = sibling.name
                let lower = name.lowercased()
                guard lower.hasPrefix(base + "."), Self.subtitleExtensions.contains((lower as NSString).pathExtension),
                      let path = sibling.virtualPath,
                      let detail = try? await api.get(path: path),
                      let url = try? PlayableURLValidator.validate(detail.rawURL),
                      let (data, response) = try? await URLSession.shared.data(from: url),
                      (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { continue }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard (try? data.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
                saved.append(.init(virtualPath: AListPath.normalize(path), fileName: name))
            }
            guard !saved.isEmpty, items.contains(where: { $0.id == item.id }) else { return }
            update(item.id) { $0.subtitles = saved }
        }
    }

    private static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "smi"]

    /// Lists every page of a folder, with each entry's virtual path set.
    private static func listAll(api: any AListAPI, folder: String) async throws -> [AListObject] {
        var page = 1
        var result: [AListObject] = []
        while true {
            let listing = try await api.list(path: folder, page: page, perPage: 200)
            for object in listing.content {
                let path = object.virtualPath.map(AListPath.normalize) ?? (try? AListPath.join(parent: folder, name: object.name))
                if let path { result.append(object.withVirtualPath(path)) }
            }
            guard listing.hasMore ?? (listing.content.count == 200) else { break }
            page += 1
        }
        return result
    }

    /// Picks up the transfers still running from an earlier launch; the ones
    /// the system lost are shown as paused.
    private func reattachTasks() {
        session.getAllTasks { [weak self] running in
            let pairs = running.compactMap { task -> (String, URLSessionDownloadTask)? in
                guard let download = task as? URLSessionDownloadTask,
                      let id = task.taskDescription.flatMap(DownloadSessionDelegate.id(from:)) else { return nil }
                return (id, download)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for (id, task) in pairs { self.tasks[id] = task }
                    var changed = false
                    for index in self.items.indices where self.items[index].state == .downloading && self.tasks[self.items[index].id] == nil {
                        self.items[index].state = .paused
                        changed = true
                    }
                    if changed { self.saveIndex() }
                }
            }
        }
    }

    // MARK: Delegate callbacks (main queue)

    fileprivate func progress(id: String, received: Int64, expected: Int64) {
        let now = Date()
        if let last = lastProgressPublish[id], now.timeIntervalSince(last) < 0.5 { return }
        lastProgressPublish[id] = now
        update(id, save: false) {
            guard $0.state == .downloading else { return }
            $0.receivedBytes = received
            if expected > 0 { $0.expectedBytes = expected }
        }
    }

    fileprivate func finish(id: String, bytes: Int64) {
        tasks[id] = nil
        lastProgressPublish[id] = nil
        try? FileManager.default.removeItem(at: resumeDataURL(for: id))
        update(id) {
            $0.state = .finished
            $0.receivedBytes = bytes
            $0.expectedBytes = bytes
            $0.finishedAt = Date()
        }
    }

    fileprivate func fail(id: String, message: String, resumeData: Data?) {
        tasks[id] = nil
        lastProgressPublish[id] = nil
        guard let item = items.first(where: { $0.id == id }), item.state == .downloading else { return }
        if let resumeData {
            try? FileManager.default.createDirectory(at: directory(for: id), withIntermediateDirectories: true)
            try? resumeData.write(to: resumeDataURL(for: id), options: .atomic)
        }
        update(id) { $0.state = .failed(message: message) }
    }

    fileprivate func didFinishBackgroundEvents() {
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    // MARK: Storage

    private func update(_ id: String, save: Bool = true, _ change: (inout DownloadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        if save { saveIndex() }
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }

    private func directory(for id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    private func resumeDataURL(for id: String) -> URL { directory(for: id).appendingPathComponent(".resume-data") }

    private func fileURL(for item: DownloadItem) -> URL {
        directory(for: item.id).appendingPathComponent(item.name)
    }

    private func prepareRoot() {
        var url = root
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func loadIndex() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: indexURL),
              let stored = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return [] }
        // A finished video whose file is gone (storage cleared) is dropped.
        return stored.filter { !$0.isFinished || FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    static func id(account: DownloadAccount, path: String) -> String {
        let digest = SHA256.hash(data: Data("\(account.baseURL)\n\(account.username)\n\(path)".utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

// MARK: - Local media for the player

extension DownloadStore: LocalMediaProviding {
    func localFile(for identity: PlaybackProgressIdentity) -> URL? {
        let account = DownloadAccount(baseURL: identity.baseURL, username: identity.username)
        let path = AListPath.normalize(identity.virtualPath)
        let id = Self.id(account: account, path: path)
        if let item = items.first(where: { $0.id == id }), item.isFinished {
            let url = fileURL(for: item)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        for item in items where item.account == account && item.isFinished {
            if let subtitle = item.subtitles.first(where: { $0.virtualPath == path }) {
                let url = directory(for: item.id).appendingPathComponent(subtitle.fileName)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
        }
        return nil
    }

    func localObjects(baseURL: String, username: String, folder: String) -> [AListObject] {
        let account = DownloadAccount(baseURL: baseURL, username: username)
        let folder = AListPath.normalize(folder)
        var objects: [AListObject] = []
        for item in items where item.account == account && item.isFinished && item.folder == folder {
            objects.append(item.object)
            for subtitle in item.subtitles {
                objects.append(AListObject(virtualPath: subtitle.virtualPath, name: subtitle.fileName, isDirectory: false))
            }
        }
        return objects
    }
}

// MARK: - Session delegate

/// Receives the background session's callbacks on its own queue. A finished
/// file must be moved before the callback returns, so that happens here; the
/// rest is handed to the store on the main queue, in order.
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private weak var store: DownloadStore?
    private let root: URL

    init(store: DownloadStore, root: URL) {
        self.store = store
        self.root = root
    }

    static func describe(id: String, fileName: String) -> String { "\(id)\n\(fileName)" }

    static func id(from description: String) -> String? {
        description.split(separator: "\n", maxSplits: 1).first.map(String.init)
    }

    private static func parts(of task: URLSessionTask) -> (id: String, fileName: String)? {
        guard let parts = task.taskDescription?.split(separator: "\n", maxSplits: 1), parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    private func onMain(_ work: @escaping @MainActor (DownloadStore) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let store = self?.store else { return }
                work(store)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let (id, _) = Self.parts(of: downloadTask) else { return }
        onMain { $0.progress(id: id, received: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, fileName) = Self.parts(of: downloadTask) else { return }
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            let message = DownloadError.server(status: response.statusCode).errorDescription ?? ""
            onMain { $0.fail(id: id, message: message, resumeData: nil) }
            return
        }
        let directory = root.appendingPathComponent(id, isDirectory: true)
        let destination = directory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? downloadTask.countOfBytesReceived
            onMain { $0.finish(id: id, bytes: size) }
        } catch {
            let message = error.localizedDescription
            onMain { $0.fail(id: id, message: message, resumeData: nil) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let (id, _) = Self.parts(of: task) else { return }
        let nsError = error as NSError
        // Pausing cancels the task; the store already shows it as paused.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled,
           nsError.userInfo[NSURLSessionDownloadTaskResumeData] == nil { return }
        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = error.localizedDescription
        onMain { $0.fail(id: id, message: message, resumeData: resumeData) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onMain { $0.didFinishBackgroundEvents() }
    }
}

/// Hands the system's background-transfer wake-up to the download store.
final class MarqueeiOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == DownloadStore.sessionIdentifier else {
            completionHandler()
            return
        }
        MainActor.assumeIsolated {
            DownloadStore.shared.backgroundCompletionHandler = completionHandler
        }
    }
}
