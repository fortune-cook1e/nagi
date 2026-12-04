enum HubMediaFilter: String, CaseIterable, Identifiable {
    case all, online, fragments, local
    var id: String { rawValue }
    var title: String {
        switch self { case .all: "全部"; case .online: "在线"; case .fragments: "片段"; case .local: "本地" }
    }
    func includes(_ source: Self?) -> Bool {
        guard let source else { return false }
        return self == .all || self == source
    }
}
