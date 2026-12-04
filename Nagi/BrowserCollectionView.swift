import SwiftUI

struct BrowserCollectionView: View {
    @Environment(LibraryModel.self) private var library
    let store: BrowserStore
    let showingHistory: Bool
    let onOpen: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: BookmarkDraft?
    @State private var confirmingClear = false
    @State private var deletingBookmark: BrowserBookmark?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if showingHistory ? store.history.isEmpty : store.bookmarks.isEmpty {
                ContentUnavailableView {
                    NagiIconLabel(
                        title: showingHistory ? "暂无历史记录" : "暂无收藏",
                        icon: showingHistory ? .clock : .star,
                        size: 40
                    )
                } description: {
                    EmptyView()
                } actions: {
                    EmptyView()
                }
            } else {
                List {
                    if showingHistory { historyRows }
                    else if store.groupsBookmarksByDomain { groupedBookmarkRows }
                    else { bookmarkRows(store.sortedBookmarks) }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .background(NagiStyle.background)
        .navigationTitle(showingHistory ? "历史记录" : "收藏")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar { navigationButtons }
        .confirmationDialog("清空历史记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { perform { try store.clearHistory() } }
            Button("取消", role: .cancel) {}
        }
        .alert("删除这条收藏？", isPresented: Binding(
            get: { deletingBookmark != nil },
            set: { if !$0 { deletingBookmark = nil } }
        ), presenting: deletingBookmark) { bookmark in
            Button("取消", role: .cancel) { deletingBookmark = nil }
            Button("删除收藏", role: .destructive) {
                deletingBookmark = nil
                perform(success: "已删除收藏") { try store.deleteBookmark(id: bookmark.id) }
            }
        } message: { bookmark in
            Text("「\(bookmark.title)」\n删除后无法恢复。")
        }
        .sheet(item: $draft) { draft in BookmarkEditor(store: store, draft: draft) }
        .alert("无法保存更改", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    @ToolbarContentBuilder
    private var navigationButtons: some ToolbarContent {
        if #available(iOS 26.0, *) {
            backButtonItem.sharedBackgroundVisibility(.hidden)
            actionButtonItem.sharedBackgroundVisibility(.hidden)
        } else {
            backButtonItem
            actionButtonItem
        }
    }

    private var backButtonItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { dismiss() } label: {
                Image(uiImage: NagiIcon.chevronLeft.nativeImage(size: 22))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(NagiStyle.primaryText)
            .accessibilityLabel("返回浏览器")
        }
    }

    private var actionButtonItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if showingHistory { confirmingClear = true }
                else { perform { try store.setBookmarkGrouping(!store.groupsBookmarksByDomain) } }
            } label: {
                Image(uiImage: (showingHistory ? NagiIcon.trash : store.groupsBookmarksByDomain ? .list : .listTree).nativeImage(size: 22))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(!showingHistory && store.groupsBookmarksByDomain ? NagiStyle.accent : NagiStyle.primaryText)
            .disabled(showingHistory && store.history.isEmpty)
            .accessibilityLabel(showingHistory ? "清空历史记录" : store.groupsBookmarksByDomain ? "切换普通列表" : "按网站分组")
            .accessibilityValue(showingHistory ? "" : store.groupsBookmarksByDomain ? "网站分组" : "普通列表")
        }
    }

    private var groupedBookmarkRows: some View {
        ForEach(store.bookmarkGroups) { group in
            let expanded = store.expandedBookmarkDomains.contains(group.domain)
            Section {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        store.toggleBookmarkGroup(group.domain)
                    }
                } label: {
                    HStack(spacing: 10) {
                        NagiIconView(.chevronRight, size: 12).foregroundStyle(NagiStyle.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text(group.domain).font(.subheadline.weight(.medium)).foregroundStyle(NagiStyle.primaryText)
                        Spacer()
                        Text("\(group.bookmarks.count)").font(.caption.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bookmark-group-" + group.domain)
                .accessibilityLabel("\(expanded ? "收起" : "展开") \(group.domain)，\(group.bookmarks.count) 条收藏")
                .listRowSeparator(.hidden)
                .listRowBackground(NagiStyle.background)
                if expanded { bookmarkRows(group.bookmarks, indent: 18) }
            }
        }
    }

    private func bookmarkRows(_ bookmarks: [BrowserBookmark], indent: CGFloat = 0) -> some View {
        ForEach(bookmarks) { bookmark in
            HStack(spacing: 8) {
                Button { onOpen(bookmark.url) } label: {
                    siteLabel(title: bookmark.title, url: bookmark.url,
                              iconData: store.iconData(for: bookmark), createdAt: bookmark.createdAt)
                }
                .buttonStyle(.plain)

                if bookmark.pinnedAt != nil {
                    NagiIconView(.pin, size: 12).foregroundStyle(NagiStyle.accent)
                        .accessibilityLabel("已置顶")
                }
                if bookmark.isShortcut {
                    NagiIconView(.house, size: 12).foregroundStyle(NagiStyle.secondary)
                        .accessibilityLabel("快捷入口")
                }
            }
            .padding(.leading, indent)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Keep the row visible until the confirmation is accepted.
                Button { deletingBookmark = bookmark } label: {
                    NagiIconLabel(title: "删除", icon: .trash)
                }.tint(.red)
                Button {
                    perform(success: bookmark.isShortcut ? "已移除快捷入口" : "已设为快捷入口") { try store.setShortcut(id: bookmark.id, enabled: !bookmark.isShortcut) }
                } label: {
                    NagiIconLabel(title: bookmark.isShortcut ? "移除入口" : "设为入口", icon: .house)
                }.tint(NagiStyle.accent)
                Button {
                    perform(success: bookmark.pinnedAt == nil ? "已置顶" : "已取消置顶") { try store.setPinned(id: bookmark.id, enabled: bookmark.pinnedAt == nil) }
                } label: {
                    NagiIconLabel(
                        title: bookmark.pinnedAt == nil ? "置顶" : "取消置顶",
                        icon: bookmark.pinnedAt == nil ? .pin : .pinOff
                    )
                }.tint(.orange)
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
                            NagiIconLabel(title: "删除", icon: .trash)
                        }.tint(.red)
                    }
                    .listRowBackground(NagiStyle.background)
                }
            }
        }
    }

    @ViewBuilder private func bookmarkActions(_ bookmark: BrowserBookmark) -> some View {
        Button {
            draft = BookmarkDraft(url: bookmark.url, title: bookmark.title, isShortcut: bookmark.isShortcut)
        } label: {
            NagiIconLabel(title: "编辑名称", icon: .pencil)
        }
        Button {
            perform(success: bookmark.pinnedAt == nil ? "已置顶" : "已取消置顶") { try store.setPinned(id: bookmark.id, enabled: bookmark.pinnedAt == nil) }
        } label: {
            NagiIconLabel(
                title: bookmark.pinnedAt == nil ? "置顶" : "取消置顶",
                icon: bookmark.pinnedAt == nil ? .pin : .pinOff
            )
        }
        Button {
            perform(success: bookmark.isShortcut ? "已移除快捷入口" : "已设为快捷入口") { try store.setShortcut(id: bookmark.id, enabled: !bookmark.isShortcut) }
        } label: {
            NagiIconLabel(title: bookmark.isShortcut ? "移除快捷入口" : "设为快捷入口", icon: .house)
        }
        Button(role: .destructive) {
            deletingBookmark = bookmark
        } label: {
            NagiIconLabel(title: "删除收藏", icon: .trash)
        }
    }

    private func siteLabel(title: String, url: URL, iconData: Data? = nil, createdAt: Date? = nil) -> some View {
        HStack(spacing: 12) {
            WebsiteIconView(title: title, data: iconData, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).foregroundStyle(NagiStyle.primaryText).lineLimit(2).multilineTextAlignment(.leading)
                Text(url.host ?? url.absoluteString).font(.caption).foregroundStyle(NagiStyle.secondary).lineLimit(1)
                if let createdAt {
                    Text("收藏于 \(Self.bookmarkDate.string(from: createdAt))")
                        .font(.caption2.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10).contentShape(Rectangle())
    }
    private static let bookmarkDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
    private func perform(success: String? = nil, _ action: () throws -> Void) {
        do { try action(); if let success { library.feedback.show(success) } }
        catch { errorMessage = "请稍后重试，原有记录已保留。" }
    }
}

struct BookmarkEditor: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    @State var draft: BookmarkDraft
    var onSave: () -> Void = {}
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
                            onSave()
                            library.feedback.show("已保存收藏")
                            dismiss()
                        } catch { errorMessage = "无法保存收藏，请稍后重试。" }
                    }
                }
            }
            .alert("保存失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("知道了", role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
        .tint(NagiStyle.accent)
    }
}
