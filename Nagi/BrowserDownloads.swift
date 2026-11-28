import Foundation

struct BrowserDownloadTransfer {
    private(set) var receivedBytes: Int64 = 0
    private(set) var totalBytes: Int64?
    private(set) var bytesPerSecond: Double?
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    init() {}

    var fractionCompleted: Double? {
        guard let totalBytes else { return nil }
        return min(Double(receivedBytes) / Double(totalBytes), 1)
    }

    var percentage: Int? { fractionCompleted.map { Int(($0 * 100).rounded(.down)) } }

    var sizeText: String {
        let received = Self.formatBytes(receivedBytes)
        return totalBytes.map { "\(received) / \(Self.formatBytes($0))" } ?? "\(received) / —"
    }

    var speedText: String {
        guard let bytesPerSecond else { return "— /s" }
        let bounded = min(max(bytesPerSecond, 0), Double(Int64.max / 2))
        return Self.formatBytes(Int64(bounded)) + "/s"
    }

    mutating func update(receivedBytes: Int64, totalBytes: Int64, at time: TimeInterval) {
        self.receivedBytes = max(receivedBytes, 0)
        self.totalBytes = totalBytes > 0 ? totalBytes : nil
        guard time.isFinite else { samples.removeAll(); bytesPerSecond = nil; return }
        if let last = samples.last, time <= last.time || self.receivedBytes < last.bytes {
            samples.removeAll()
        }
        samples.append((time, self.receivedBytes))
        // A short rolling window smooths bursts without retaining a stale speed during stalls.
        while samples.count > 2 && samples[1].time <= time - 2 { samples.removeFirst() }
        guard let first = samples.first, time > first.time else { bytesPerSecond = nil; return }
        let rate = Double(self.receivedBytes - first.bytes) / (time - first.time)
        bytesPerSecond = rate.isFinite ? max(rate, 0) : nil
    }

    mutating func finish(receivedBytes: Int64) {
        self.receivedBytes = max(receivedBytes, 0)
        totalBytes = self.receivedBytes > 0 ? self.receivedBytes : nil
        samples.removeAll()
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }
}

enum BrowserDownloadPolicy {
    static func isDownloadLink(_ url: URL) -> Bool {
        guard BrowserAddress.isBrowsableURL(url) else { return false }
        if url.pathExtension.lowercased() == "mp4" { return true }
        let routes: Set<String> = ["download", "downloads", "download.php", "dl", "d"]
        if url.pathComponents.contains(where: { routes.contains($0.lowercased()) }) { return true }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            ["download", "download_file", "downloadfile", "attachment"].contains($0.name.lowercased()) &&
            !["0", "false"].contains(($0.value ?? "").lowercased())
        } == true
    }

    static func shouldStart(_ url: URL, declaredDownload: Bool, linkActivated: Bool, recentDownloadGesture: Bool = false) -> Bool {
        guard BrowserAddress.isBrowsableURL(url) else { return false }
        // A normal HTML /downloads page must remain browsable. Endpoint-style
        // links need the user's explicit quality/download-file selection.
        return declaredDownload || (linkActivated && url.pathExtension.lowercased() == "mp4") ||
            (recentDownloadGesture && isDownloadLink(url))
    }

    static let intentScript = #"""
    (() => {
      document.addEventListener('click', event => {
        if (!event.isTrusted) return;
        const target = event.target instanceof Element ? event.target : event.target?.parentElement;
        if (!target) return;
        const control = target.closest('a,button,[role="button"]') || target;
        const label = (control.textContent || '').trim();
        if (target.closest('a[download],[data-download-file]') || /\b\d{3,4}p\b/i.test(label)) {
          const link = target.closest('a[href]');
          const href = link?.getAttribute('href') || '';
          window.webkit.messageHandlers.nagiDownloadGesture.postMessage({
            href: href && !href.startsWith('#') ? link.href : ''
          });
        }
      }, true);
    })();
    """#

    static func isAttachment(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse,
              let value = response.value(forHTTPHeaderField: "Content-Disposition") else { return false }
        return value.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "attachment"
    }

    static func filename(response: URLResponse, suggestedFilename: String) -> String? {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        let mime = (response.mimeType ?? "").lowercased().split(separator: ";").first.map(String.init) ?? ""
        let name = suggestedFilename.replacingOccurrences(of: "\\", with: "/")
        let leaf = (name as NSString).lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        var safe = String(String.UnicodeScalarView(leaf)).trimmingCharacters(in: .whitespacesAndNewlines)
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.isEmpty { safe = "视频" }
        let isMP4 = (safe as NSString).pathExtension.lowercased() == "mp4" || response.url?.pathExtension.lowercased() == "mp4"
        switch mime {
        case "video/mp4", "application/mp4": break
        case "application/octet-stream", "binary/octet-stream", "": guard isMP4 else { return nil }
        default: return nil
        }
        if (safe as NSString).pathExtension.lowercased() == "mp4" { safe = (safe as NSString).deletingPathExtension }
        // Bound the on-disk name by bytes, leaving room for the extension and collision suffixes.
        while safe.utf8.count > 180 { safe.removeLast() }
        return safe + ".mp4"
    }
}

#if canImport(UIKit)
import AVFoundation
import Observation
import WebKit

@MainActor
@Observable
final class BrowserDownloads: NSObject, WKDownloadDelegate {
    private(set) var status: String?
    private(set) var transfer = BrowserDownloadTransfer()
    var progress: Double? { transfer.fractionCompleted }
    private(set) var isActive = false
    private(set) var isSaving = false
    @ObservationIgnored var onComplete: (@MainActor (URL, String) async throws -> Void)?
    @ObservationIgnored private var current: WKDownload?
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var destination: URL?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var responseExpectedBytes: Int64?

    // Interrupted transfers are not library videos. Clear only our own staging area,
    // once per process, so recreating a view cannot remove an active download.
    private static let stagingRoot: URL = {
        let root = URL.cachesDirectory.appendingPathComponent("BrowserDownloads", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        return root
    }()

    override init() {
        super.init()
        _ = Self.stagingRoot
    }

    @discardableResult
    func start(_ request: URLRequest, in webView: WKWebView) -> Bool {
        guard !isActive, let url = request.url, BrowserAddress.isBrowsableURL(url) else { return false }
        let id = begin()
        // Keep WebKit's session and the original request, including signed URLs and POST bodies.
        webView.startDownload(using: request) { [weak self] download in
            guard let self, token == id else { download.cancel { _ in }; return }
            attach(download, id: id)
        }
        return true
    }

    func receive(_ download: WKDownload) {
        guard !isActive else { download.cancel { _ in }; return }
        attach(download, id: begin())
    }

    private func begin() -> UUID {
        let id = UUID()
        token = id
        isActive = true
        isSaving = false
        transfer = BrowserDownloadTransfer()
        responseExpectedBytes = nil
        status = "正在准备下载…"
        return id
    }

    private func attach(_ download: WKDownload, id: UUID) {
        current = download
        download.delegate = self
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self, weak download] in
            while !Task.isCancelled {
                guard let value = download?.progress, self?.token == id, self?.isSaving == false else { return }
                let total = value.totalUnitCount > 0 ? value.totalUnitCount : (self?.responseExpectedBytes ?? -1)
                self?.transfer.update(receivedBytes: value.completedUnitCount, totalBytes: total,
                                      at: ProcessInfo.processInfo.systemUptime)
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard current === download, let id = token else { completionHandler(nil); return }
        guard let name = BrowserDownloadPolicy.filename(response: response, suggestedFilename: suggestedFilename) else {
            completionHandler(nil)
            finish(id, message: "未获得可下载的 MP4 视频，请检查网页提供的下载链接。")
            return
        }
        do {
            let folder = Self.stagingRoot.appendingPathComponent(id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            let destination = folder.appendingPathComponent(name)
            self.destination = destination
            responseExpectedBytes = response.expectedContentLength > 0 ? response.expectedContentLength : nil
            status = "正在下载：\(name)"
            completionHandler(destination)
        } catch {
            completionHandler(nil)
            finish(id, message: "无法创建下载文件，请检查设备剩余空间。")
        }
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        // A CDN redirect is part of the download, not a new browser tab.
        decisionHandler(request.url.map(BrowserAddress.isBrowsableURL) == true ? .allow : .cancel)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard current === download, let id = token, let destination else { return }
        progressTask?.cancel()
        progressTask = nil
        let fileSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        transfer.finish(receivedBytes: fileSize.map { Int64($0) } ?? max(download.progress.completedUnitCount, transfer.receivedBytes))
        isSaving = true
        status = "正在加入视频列表…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let asset = AVURLAsset(url: destination)
                let (playable, protected) = try await asset.load(.isPlayable, .hasProtectedContent)
                guard playable, !protected, let onComplete else { throw CocoaError(.fileReadCorruptFile) }
                try await onComplete(destination, destination.lastPathComponent)
                finish(id, message: "已加入普通视频列表")
            } catch {
                finish(id, message: "视频未能加入列表，请检查视频格式和设备剩余空间。")
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard current === download, let id = token else { return }
        finish(id, message: "下载失败，请返回网页重试。")
    }

    func cancel() {
        guard isActive, !isSaving else { return }
        let download = current
        let folder = folder
        reset()
        status = "已取消下载"
        if let download {
            download.cancel { _ in if let folder { try? FileManager.default.removeItem(at: folder) } }
        } else if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func dismissStatus() { if !isActive { status = nil } }

    private func finish(_ id: UUID, message: String) {
        guard token == id else { return }
        let folder = folder
        reset()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        status = message
    }

    private func reset() {
        current?.delegate = nil
        progressTask?.cancel()
        progressTask = nil
        current = nil
        token = nil
        folder = nil
        destination = nil
        isActive = false
        isSaving = false
        transfer = BrowserDownloadTransfer()
        responseExpectedBytes = nil
    }
}
#endif
