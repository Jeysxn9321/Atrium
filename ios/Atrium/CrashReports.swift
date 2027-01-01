import Foundation
import MetricKit
import UIKit

/// Keeps the technical details iOS records about crashes and freezes, on this device only. Nothing is sent by itself:
/// the person shares them from the settings. Nothing about what is watched or listened to is collected.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
    private static let shared = CrashReports()
    private static let kept = 10

    private static var folder: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Call once at launch.
    static func start() {
        MXMetricManager.shared.add(shared)
    }

    /// The reports kept, newest first.
    static var files: [URL] {
        guard let dir = folder,
              let all = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return all.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {}   // measurements are not kept

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard let dir = Self.folder else { return }
        let stamp = ISO8601DateFormatter()
        for (i, payload) in payloads.enumerated() {
            let crashes = payload.crashDiagnostics?.count ?? 0
            let hangs = payload.hangDiagnostics?.count ?? 0
            guard crashes + hangs > 0 else { continue }
            let name = stamp.string(from: payload.timeStampEnd).replacingOccurrences(of: ":", with: "-")
            try? payload.jsonRepresentation().write(to: dir.appendingPathComponent("\(name)-\(i).json"), options: .atomic)
        }
        Self.files.dropFirst(Self.kept).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private static var header: String {
        let info = Bundle.main.infoDictionary ?? [:]
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return """
        App: \(info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "")
        Version: \(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))
        iOS: \(UIDevice.current.systemVersion)
        Device: \(model)

        """
    }

    /// One text file with every report, shared with the system's share sheet.
    static func share(from controller: UIViewController, source: UIView?) {
        var text = header
        let reports = files
        if reports.isEmpty { text += "\nNo crash was recorded.\n" }
        for file in reports {
            guard let json = try? String(contentsOf: file, encoding: .utf8) else { continue }
            text += "\n--- \(file.deletingPathExtension().lastPathComponent) ---\n\(json)\n"
        }
        // an error message inside a report could quote a web address, and addresses can be private: taken out
        text = text.replacingOccurrences(of: #"[A-Za-z][A-Za-z0-9+.\-]*:(\\?/){2}[^\s"]+"#, with: "(address removed)", options: .regularExpression)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("crash-report.txt")
        guard (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil else { return }
        offer(out, from: controller, source: source)
    }

    /// The share sheet for a file (the report here, and the files the page makes).
    static func offer(_ out: URL, from controller: UIViewController, source: UIView?) {
        let sheet = UIActivityViewController(activityItems: [out], applicationActivities: nil)
        let anchor: UIView = source ?? controller.view
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = source == nil
            ? CGRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 1, height: 1) : anchor.bounds
        controller.present(sheet, animated: true)
    }
}
