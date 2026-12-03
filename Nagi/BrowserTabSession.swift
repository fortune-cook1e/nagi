import Foundation
import Observation

struct BrowserTab: Codable, Identifiable, Equatable {
    let id: UUID
    var url: URL?
    var title: String
    var displayTitle: String { url == nil ? "新标签页" : (title.isEmpty ? url?.host ?? "网页" : title) }
}

@MainActor
@Observable
final class BrowserTabSession {
    private struct Snapshot: Codable {
        let tabs: [BrowserTab]
        let selectedID: UUID
    }
    private(set) var tabs: [BrowserTab]
    private(set) var selectedID: UUID
    // Most recent first. This is never persisted: restoration loads one page only.
    private(set) var residentIDs: [UUID]
    var errorMessage: String?
    private let fileURL: URL
    private var preservesUnreadableFile = false

    init(fileURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Browser/tabs.json")) {
        self.fileURL = fileURL
        let empty = BrowserTab(id: UUID(), url: nil, title: "")
        tabs = [empty]
        selectedID = empty.id
        residentIDs = [empty.id]
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
            guard (1...10).contains(saved.tabs.count), Set(saved.tabs.map(\.id)).count == saved.tabs.count,
                  saved.tabs.contains(where: { $0.id == saved.selectedID }),
                  saved.tabs.allSatisfy({ $0.url.map(BrowserAddress.isBrowsableURL) ?? true }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            tabs = saved.tabs
            selectedID = saved.selectedID
            residentIDs = [selectedID]
        } catch {
            preservesUnreadableFile = true
            errorMessage = "无法恢复标签页，原数据已保留。"
        }
    }

    @discardableResult
    func add(url: URL? = nil) -> UUID? {
        guard tabs.count < 10, url.map(BrowserAddress.isBrowsableURL) ?? true else { return nil }
        let tab = BrowserTab(id: UUID(), url: url, title: "")
        tabs.append(tab)
        select(tab.id)
        return tab.id
    }

    func select(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedID = id
        residentIDs = Array(([id] + residentIDs.filter { $0 != id }).prefix(4))
        persist()
    }

    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        removePreview(id)
        tabs.remove(at: index)
        residentIDs.removeAll { $0 == id }
        if tabs.isEmpty {
            let empty = BrowserTab(id: UUID(), url: nil, title: "")
            tabs = [empty]
            select(empty.id)
        } else if selectedID == id {
            select(tabs[max(0, index - 1)].id)
        } else { persist() }
    }

    func update(id: UUID, url: URL?, title: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }),
              url.map(BrowserAddress.isBrowsableURL) ?? true else { return }
        let updated = BrowserTab(id: id, url: url, title: url == nil ? "" : title)
        guard tabs[index] != updated else { return }
        if tabs[index].url != url { removePreview(id) }
        tabs[index] = updated
        persist()
    }

    func releaseBackgroundPages() { residentIDs = [selectedID] }

    func previewData(for id: UUID) -> Data? {
        guard tabs.contains(where: { $0.id == id && $0.url != nil }),
              let data = try? Data(contentsOf: previewURL(id)), data.count <= 2_000_000 else { return nil }
        return data
    }

    func savePreview(_ data: Data, for id: UUID, url: URL) throws {
        guard !preservesUnreadableFile, data.count <= 2_000_000,
              tabs.contains(where: { $0.id == id && $0.url == url }) else { return }
        let file = previewURL(id)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func previewURL(_ id: UUID) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("Previews").appendingPathComponent(id.uuidString + ".jpg")
    }

    private func removePreview(_ id: UUID) { try? FileManager.default.removeItem(at: previewURL(id)) }

    private func persist() {
        guard !preservesUnreadableFile else { return }
        do {
            let data = try JSONEncoder().encode(Snapshot(tabs: tabs, selectedID: selectedID))
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch { errorMessage = "无法保存标签页，当前页面仍可继续使用。" }
    }
}
