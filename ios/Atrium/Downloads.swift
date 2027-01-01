import Foundation
import UIKit
import Network
import CryptoKit

/// A film or an episode kept on this device. Its address is never part of it: an address holds a private key.
struct DownloadItem: Codable {
    var key: String                 // the page's id of the film or episode
    var type = "movie"
    var root = ""                   // the series it belongs to
    var title = ""
    var sub = ""
    var q = ""
    var lang = "eng"
    var subs = ""
    var season = 0
    var episode = 0
    var state = "downloading"       // downloading, waiting, done, failed
    var have: Int64 = 0
    var total: Int64 = 0
    var at: Double = 0              // when it was asked for (milliseconds, as the page counts)
    var pos: Double = 0             // where it was left, in seconds
    var dur: Double = 0
    var posAt: Double = 0
    var fail = ""                   // why it failed, as a code the page puts into words
    var file = ""                   // the file's name in the folder
    var cell = false                // may use mobile data
}

/// Downloads films with a background session, so they go on with Atrium closed. Used from the main thread only
/// (the session calls back there too).
final class Downloads: NSObject, URLSessionDownloadDelegate {
    static let identifier = "app.atrium.downloads"
    private static let spare: Int64 = 500_000_000   // left free on the device
    private static let smallest = 100_000           // anything smaller is an error answer, not a film
    private static let extensions: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts"]

    static let shared: Downloads = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 2
        return Downloads(folder: base.appendingPathComponent("Downloads", isDirectory: true), configuration: config)
    }()

    var onChange: (() -> Void)?
    var onArt: ((String) -> Void)?
    var playing: String?                    // the download on the screen: never removed
    var backgroundDone: (() -> Void)?       // iOS woke the app for the session: told when everything is handled

    private(set) var items: [String: DownloadItem] = [:]
    private let folder: URL
    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var resumed: Set<String> = []   // going on from resume data, and not a byte further yet
    private let monitor = NWPathMonitor()
    private var hasNetwork = true
    private var onCellular = false
    private var publishWork: DispatchWorkItem?
    private var published = Date.distantPast

    init(folder: URL, configuration: URLSessionConfiguration) {
        var dir = folder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        self.folder = dir
        super.init()
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            for item in saved { items[item.key] = item }
        }
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            let cellular = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            DispatchQueue.main.async {
                guard let self, up != self.hasNetwork || cellular != self.onCellular else { return }
                self.hasNetwork = up
                self.onCellular = cellular
                self.onChange?()
            }
        }
        monitor.start(queue: DispatchQueue(label: "atrium.downloads.network"))
        session.getAllTasks { [weak self] all in
            DispatchQueue.main.async { self?.adopt(all) }
        }
    }

    /// For the tests: lets a store go.
    func invalidate() {
        onChange = nil
        onArt = nil
        monitor.cancel()
        session.invalidateAndCancel()
        tasks.removeAll()
        items.removeAll()   // what the cancelled tasks still say is not written down
    }

    /// After a launch: the tasks the system kept are taken back; what says it is running and has none was interrupted.
    private func adopt(_ all: [URLSessionTask]) {
        for case let task as URLSessionDownloadTask in all where task.state == .running || task.state == .suspended {
            guard let key = task.taskDescription, let item = items[key], isGoing(item) else { task.cancel(); continue }
            if let mine = tasks[key] {
                if mine.taskIdentifier != task.taskIdentifier { task.cancel() }
            } else {
                tasks[key] = task
            }
        }
        // a moment later: what finished while the app was closed is still on its way to the delegate
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            let lost = self.items.values.filter { self.isGoing($0) && self.tasks[$0.key] == nil }
            for item in lost { self.fail(item.key, "network", keepResume: true) }
        }
    }

    // MARK: what the page asks for

    static func validKey(_ key: String) -> Bool {
        key.range(of: #"\A[A-Za-z0-9:_-]{1,80}\z"#, options: .regularExpression) != nil
    }

    /// Starts (or starts again) a download. False when the request itself is refused.
    @discardableResult
    func add(_ new: DownloadItem, from url: URL, art: URL? = nil) -> Bool {
        let key = new.key
        guard Self.validKey(key), url.scheme == "https" else { return false }
        if let art { fetchArt(art, for: key) }
        let old = items[key]
        if old?.state == "done" && fileURL(key) != nil { publish(); return true }
        // already on its way; only "now on mobile data too" starts it again
        if let old, tasks[key] != nil, old.cell || !new.cell { return true }
        tasks[key]?.cancel()
        tasks[key] = nil
        var item = new
        item.state = "downloading"
        item.fail = ""
        item.file = ""
        item.at = Date().timeIntervalSince1970 * 1000
        item.pos = old?.pos ?? 0
        item.dur = old?.dur ?? 0
        item.posAt = old?.posAt ?? 0
        items[key] = item
        if !hasNetwork { fail(key, "offline", keepResume: true); return true }
        if let free = freeSpace, free < Self.spare { fail(key, "space", keepResume: true); return true }

        let task: URLSessionDownloadTask
        // resume data remembers the address and the mobile data choice it was made with
        if let old, old.state == "failed", old.cell == new.cell, let data = try? Data(contentsOf: resumeFile(key)) {
            item.have = old.have
            item.total = old.total
            items[key] = item
            resumed.insert(key)
            task = session.downloadTask(withResumeData: data)
        } else {
            resumed.remove(key)
            try? FileManager.default.removeItem(at: resumeFile(key))
            var request = URLRequest(url: url)
            request.allowsCellularAccess = new.cell
            task = session.downloadTask(with: request)
        }
        task.taskDescription = key
        tasks[key] = task
        task.resume()
        publish()
        return true
    }

    /// Cancels or deletes. The file on the screen stays.
    @discardableResult
    func remove(_ key: String) -> Bool {
        guard key != playing, let item = items[key] else { return false }
        tasks[key]?.cancel()
        tasks[key] = nil
        resumed.remove(key)
        items[key] = nil
        if !item.file.isEmpty { try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.file)) }
        try? FileManager.default.removeItem(at: resumeFile(key))
        try? FileManager.default.removeItem(at: artFile(key))
        publish()
        return true
    }

    /// The file of a finished download. Only ever made from the index: no path comes from outside.
    func fileURL(_ key: String) -> URL? {
        guard let item = items[key], item.state == "done", !item.file.isEmpty else { return nil }
        let url = folder.appendingPathComponent(item.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Kept on the device, so that it goes on from there with no network too.
    func setPosition(_ key: String, pos: Double, dur: Double, ended: Bool) {
        guard var item = items[key], pos.isFinite, dur.isFinite, ended || pos > 1 else { return }
        let over = ended || (dur > 0 && pos >= dur * 0.92)
        item.pos = over ? 0 : pos
        if dur > 0 { item.dur = dur }
        item.posAt = Date().timeIntervalSince1970 * 1000
        items[key] = item
        publish()
    }

    /// For the page: what there is, without file names.
    func list() -> [[String: Any]] {
        items.values.sorted { $0.at > $1.at }.map { i -> [String: Any] in
            var state = i.state
            if state == "downloading" && (!hasNetwork || (!i.cell && onCellular)) { state = "waiting" }
            return ["key": i.key, "type": i.type, "root": i.root, "title": i.title, "sub": i.sub, "q": i.q,
                    "lang": i.lang, "subs": i.subs, "season": i.season, "episode": i.episode, "state": state,
                    "have": i.have, "total": i.total, "at": i.at, "pos": i.pos, "dur": i.dur, "posAt": i.posAt,
                    "fail": i.fail, "cell": i.cell]
        }
    }

    /// nil when the system does not say.
    var freeSpace: Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
        return free
    }

    func art(_ key: String) -> Data? {
        items[key] == nil ? nil : try? Data(contentsOf: artFile(key))
    }

    // MARK: files

    private var index: URL { folder.appendingPathComponent("index.json") }
    private func name(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func resumeFile(_ key: String) -> URL { folder.appendingPathComponent(name(key) + ".resume") }
    private func artFile(_ key: String) -> URL { folder.appendingPathComponent(name(key) + ".jpg") }

    private func save() {
        guard let data = try? JSONEncoder().encode(Array(items.values)) else { return }
        try? data.write(to: index, options: .atomic)
    }

    /// Writes the index and tells the page: at once, or for progress at most once a second.
    private func publish(soon: Bool = false) {
        if soon {
            if publishWork != nil { return }
            let wait = 1 - Date().timeIntervalSince(published)
            if wait > 0 {
                let work = DispatchWorkItem { [weak self] in self?.publish() }
                publishWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
                return
            }
        }
        publishWork?.cancel()
        publishWork = nil
        published = Date()
        save()
        onChange?()
    }

    private func fetchArt(_ url: URL, for key: String) {
        guard url.scheme == "https", !FileManager.default.fileExists(atPath: artFile(key).path) else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, data.count < 10_000_000, let image = UIImage(data: data), image.size.width > 0 else { return }
            let width = min(400, image.size.width * image.scale)
            let size = CGSize(width: width, height: width * image.size.height / image.size.width)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            DispatchQueue.main.async {
                guard let self, self.items[key] != nil else { return }
                try? jpeg.write(to: self.artFile(key), options: .atomic)
                self.onArt?(key)
            }
        }.resume()
    }

    // MARK: the session

    private func isGoing(_ item: DownloadItem) -> Bool { item.state == "downloading" || item.state == "waiting" }

    /// The key a task works for; nil for one that was cancelled or replaced.
    private func key(of task: URLSessionTask) -> String? {
        guard let key = task.taskDescription, items[key] != nil else { return nil }
        if let mine = tasks[key], mine.taskIdentifier != task.taskIdentifier { return nil }
        return key
    }

    /// An answer that is not a film: an error, a web page, a playlist.
    private func refusal(_ task: URLSessionTask) -> String? {
        guard let http = task.response as? HTTPURLResponse else { return nil }
        if !(200..<300).contains(http.statusCode) { return "status" }
        let mime = (http.mimeType ?? "").lowercased()
        if ["text/html", "json", "mpegurl", "m3u8"].contains(where: { mime.contains($0) })
            || http.url?.pathExtension.lowercased() == "m3u8" { return "type" }
        return nil
    }

    private func fail(_ key: String, _ why: String, keepResume: Bool = false) {
        tasks[key]?.cancel()
        tasks[key] = nil
        resumed.remove(key)
        if !keepResume { try? FileManager.default.removeItem(at: resumeFile(key)) }
        guard var item = items[key] else { return }
        item.state = "failed"
        item.fail = why
        items[key] = item
        publish()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = key(of: downloadTask), var item = items[key], isGoing(item) else { return }
        if let why = refusal(downloadTask) { fail(key, why); return }
        resumed.remove(key)
        item.state = "downloading"
        item.have = totalBytesWritten
        item.total = max(0, totalBytesExpectedToWrite)
        items[key] = item
        if totalBytesExpectedToWrite > 0, let free = freeSpace, free < totalBytesExpectedToWrite - totalBytesWritten + Self.spare {
            fail(key, "space")
            return
        }
        publish(soon: true)
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        guard let key = key(of: task), var item = items[key], isGoing(item) else { return }
        item.state = "waiting"
        items[key] = item
        publish()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // "failed" too: a file can arrive after the launch check gave up on it
        guard let key = key(of: downloadTask), var item = items[key], item.state != "done" else { return }
        if let why = refusal(downloadTask) { fail(key, why); return }
        let size = (try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size >= Self.smallest else { fail(key, "tiny"); return }
        let suggested = ((downloadTask.response?.suggestedFilename ?? "") as NSString).pathExtension
        let found = [downloadTask.originalRequest?.url?.pathExtension, downloadTask.currentRequest?.url?.pathExtension, suggested]
            .compactMap { $0?.lowercased() }.first { Self.extensions.contains($0) }
        let file = name(key) + "." + (found ?? "mkv")
        let target = folder.appendingPathComponent(file)
        // now: the system deletes the temporary file when this returns
        try? FileManager.default.removeItem(at: target)
        do { try FileManager.default.moveItem(at: location, to: target) } catch { fail(key, "file"); return }
        item.state = "done"
        item.fail = ""
        item.file = file
        item.have = Int64(size)
        item.total = Int64(size)
        items[key] = item
        tasks[key] = nil
        resumed.remove(key)
        try? FileManager.default.removeItem(at: resumeFile(key))
        publish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let key = key(of: task), let item = items[key], isGoing(item) else { return }
        let e = error as NSError
        // Resume data that did not move is dropped: the next try asks with the fresh address from the page.
        var keep = false
        if !resumed.contains(key), let data = e.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            keep = (try? data.write(to: resumeFile(key), options: .atomic)) != nil
        }
        tasks[key] = nil
        let why = e.code == NSURLErrorNotConnectedToInternet ? "offline" : (e.code == NSURLErrorCannotWriteToFile ? "space" : "network")
        fail(key, why, keepResume: keep)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        publish()
        backgroundDone?()
        backgroundDone = nil
    }
}
