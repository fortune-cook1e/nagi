import Foundation

enum MangaRoute: Hashable, Identifiable {
    var id: Self { self }
    case shelf, chapters(String), reader(UUID)
}

/// One navigation stack; an initial reader is the root, never a second presentation.
struct MangaNavigationState {
    var root: MangaRoute
    var path: [MangaRoute] = []
    init(series: String? = nil, readerID: UUID? = nil) {
        if let readerID { root = .reader(readerID) }
        else if let series { root = .chapters(series) }
        else { root = .shelf }
    }
    mutating func read(_ id: UUID) {
        if case .reader = path.last { path[path.count - 1] = .reader(id) }
        else if path.isEmpty, case .reader = root { root = .reader(id) }
        else { path.append(.reader(id)) }
    }
}
