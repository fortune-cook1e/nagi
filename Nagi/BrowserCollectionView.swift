import SwiftUI

struct BrowserCollectionView: View {
    let store: BrowserStore
    let showingHistory: Bool
    let onOpen: (URL) -> Void
    @State private var draft: BookmarkDraft?
    @State private var confirmingClear = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if showingHistory ? store.history.isEmpty : store.bookmarks.isEmpty {
                ContentUnavailableView(showingHistory ? "暂无历史记录" : "暂无收藏",
                                       systemImage: showingHistory ? "clock" : "star")
            } else {
                List {
                    if showingHistory { historyRows }
                    else { bookmarkRows }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .background(NagiStyle.background)
        .navigationTitle(showingHistory ? "历史记录" : "收藏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showingHistory {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { confirmingClear = true } label: { Image(systemName: "trash") }
                        .disabled(store.history.isEmpty).accessibilityLabel("清空历史记录")
                }
            }
        }
        .confirmationDialog("清空历史记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { perform { try store.clearHistory() } }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $draft) { draft in BookmarkEditor(store: store, draft: draft) }
        .alert("无法保存更改", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var bookmarkRows: some View {
        ForEach(store.bookmarks) { bookmark in
            HStack(spacing: 8) {
                Button { onOpen(bookmark.url) } label: {
                    siteLabel(title: bookmark.title, url: bookmark.url)
                }.buttonStyle(.plain)
                if bookmark.isShortcut {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(NagiStyle.accent)
                        .accessibilityLabel("快捷入口")
                }
                Menu { bookmarkActions(bookmark) } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }.accessibilityLabel("管理收藏：\(bookmark.title)")
            }
            .contextMenu { bookmarkActions(bookmark) }
            .listRowBackground(NagiStyle.background)
        }
    }

    private var historyRows: some View {
        let grouped = Dictionary(grouping: store.history) { Calendar.current.startOfDay(for: $0.visitedAt) }
        return ForEach(grouped.keys.sorted(by: >), id: \.self) { date in
            Section(dayTitle(date)) {
                ForEach(grouped[date] ?? []) { entry in
                    Button { onOpen(entry.url) } label: {
                        HStack(spacing: 12) {
                            siteLabel(title: entry.title, url: entry.url)
                            Text(entry.visitedAt, style: .time)
                                .font(.caption.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(allowsFullSwipe: false) {
                        Button { perform { try store.deleteHistory(id: entry.id) } } label: {
                            Label("删除", systemImage: "trash")
                        }.tint(.red)
                    }
                    .listRowBackground(NagiStyle.background)
                }
            }
        }
    }

    @ViewBuilder private func bookmarkActions(_ bookmark: BrowserBookmark) -> some View {
        Button("编辑", systemImage: "pencil") {
            draft = BookmarkDraft(url: bookmark.url, title: bookmark.title, isShortcut: bookmark.isShortcut)
        }
        Button(bookmark.isShortcut ? "移除快捷入口" : "设为快捷入口", systemImage: bookmark.isShortcut ? "pin.slash" : "pin") {
            perform { try store.setShortcut(id: bookmark.id, enabled: !bookmark.isShortcut) }
        }
        Button("删除收藏", systemImage: "trash", role: .destructive) {
            perform { try store.deleteBookmark(id: bookmark.id) }
        }
    }

    private func siteLabel(title: String, url: URL) -> some View {
        HStack(spacing: 12) {
            Text(String(title.prefix(1)).uppercased())
                .font(.headline).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
                Text(url.host ?? url.absoluteString).font(.caption).foregroundStyle(NagiStyle.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10).contentShape(Rectangle())
    }
    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = "请稍后重试，原有记录已保留。" }
    }
}

struct BookmarkEditor: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    @State var draft: BookmarkDraft
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $draft.title)
                LabeledContent("网址", value: draft.url.host ?? draft.url.absoluteString)
                Toggle("添加到快捷入口", isOn: $draft.isShortcut)
            }
            .scrollContentBackground(.hidden).background(NagiStyle.background)
            .navigationTitle(store.bookmark(for: draft.url) == nil ? "收藏网页" : "编辑收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try store.saveBookmark(url: draft.url, title: draft.title, isShortcut: draft.isShortcut)
                            dismiss()
                        } catch { errorMessage = "无法保存收藏，请稍后重试。" }
                    }
                }
            }
            .alert("保存失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("知道了", role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
        .preferredColorScheme(.dark).tint(NagiStyle.accent)
    }
}
