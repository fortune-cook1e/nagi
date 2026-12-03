import SwiftUI

private enum TrashConfirmation {
    case video(TrashedVideo)
    case online(OnlineVideo)
    case manga(MangaChapter)
    case all(count: Int, bytes: Int64)
    var title: String {
        switch self { case .video, .online, .manga: "永久删除这个项目？"; case .all: "清空回收站？" }
    }
    var message: String {
        switch self {
        case .video(let item):
            "\(item.originalName) · \(ByteCountFormatter.string(fromByteCount: item.video.size, countStyle: .file))\n删除后无法恢复。"
        case .manga(let item): "\(item.book) · \(item.title)\n删除后无法恢复。"
        case .online(let item): "\(item.title)\n收藏记录删除后无法恢复。"
        case .all(let count, let bytes):
            "\(count) 个项目 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))\n删除后无法恢复。"
        }
    }
}

struct TrashView: View {
    let library: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmation: TrashConfirmation?
    private var bytes: Int64 { library.trashedVideos.reduce(0) { $0 + $1.video.size } }
    private var onlineItems: [OnlineVideo] { library.online.trashItems(unlocked: library.trashUnlocked && library.vault.isUnlocked) }
    private var mangaItems: [MangaChapter] { library.manga.trashItems(unlocked: library.trashUnlocked && library.vault.isUnlocked) }
    private var count: Int { library.trashedVideos.count + onlineItems.count + mangaItems.count }

    var body: some View {
        NavigationStack {
            Group {
                if library.trashUnlocked && scenePhase == .active {
                    VStack(spacing: 0) {
                        HStack {
                            Text("\(count) 个项目 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                            Spacer()
                            Text("保留 7 天")
                        }
                        .font(.caption).foregroundStyle(NagiStyle.secondary)
                        .padding(.horizontal, 24).padding(.vertical, 16)
                        if count == 0 {
                            Spacer()
                            VStack(spacing: 16) {
                                NagiIconView(.trash, size: 36)
                                Text("回收站是空的").font(.subheadline)
                            }.foregroundStyle(NagiStyle.secondary)
                            Spacer()
                        } else {
                            List {
                                ForEach(library.trashedVideos) { item in
                                    VideoRow(video: item.video, displayTitle: item.title,
                                             footer: "剩余 \(item.remainingDays()) 天")
                                        .accessibilityValue("\(ByteCountFormatter.string(fromByteCount: item.video.size, countStyle: .file))，剩余 \(item.remainingDays()) 天")
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button { confirmation = .video(item) } label: {
                                                NagiIconLabel(title: "删除", icon: .trash)
                                            }.tint(.red)
                                            Button { Task { await library.restore(item) } } label: {
                                                NagiIconLabel(title: "恢复", icon: .undo)
                                            }.tint(NagiStyle.accent)
                                        }
                                        .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
                                        .listRowBackground(NagiStyle.background)
                                        .listRowSeparatorTint(.white.opacity(0.08))
                                }
                                ForEach(mangaItems) { item in
                                    VStack(alignment: .leading) {
                                        Text(item.book)
                                        Text(item.title).font(.caption).foregroundStyle(NagiStyle.secondary)
                                    }
                                    .listRowBackground(NagiStyle.background)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) { confirmation = .manga(item) } label: { NagiIconLabel(title: "删除", icon: .trash) }
                                        Button {
                                            do { try library.manga.restore(item.id, unlocked: library.trashUnlocked) }
                                            catch { library.errorMessage = "恢复失败，请重试。" }
                                        } label: { NagiIconLabel(title: "恢复", icon: .undo) }
                                    }
                                }
                                ForEach(onlineItems) { item in
                                    OnlineVideoRow(video: item, store: library.online, footer: "剩余 \(item.remainingDays()) 天")
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button { confirmation = .online(item) } label: { NagiIconLabel(title: "删除", icon: .trash) }.tint(.red)
                                            Button { library.restoreOnline(item.id) } label: { NagiIconLabel(title: "恢复", icon: .undo) }.tint(NagiStyle.accent)
                                        }
                                        .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
                                        .listRowBackground(NagiStyle.background)
                                        .listRowSeparatorTint(.white.opacity(0.08))
                                }
                            }
                            .listStyle(.plain).scrollContentBackground(.hidden)
                            .disabled(library.trashBusy)
                        }
                        Text("到期后，在 App 打开时自动清理")
                            .font(.caption2).foregroundStyle(NagiStyle.secondary).padding(16)
                    }
                } else {
                    NagiStyle.background.overlay(NagiIconView(.lock, size: 34))
                }
            }
            .background(NagiStyle.background)
            .navigationTitle("回收站")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { library.closeTrash() } label: { NagiIconView(.chevronLeft) }
                        .accessibilityLabel("返回视频列表")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { confirmation = .all(count: count, bytes: bytes) }
                        .foregroundStyle(.red)
                        .disabled(count == 0 || library.trashBusy || !library.trashUnlocked)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(NagiStyle.accent)
        .alert(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { request in
            Button("取消", role: .cancel) { confirmation = nil }
            Button("永久删除", role: .destructive) {
                Task {
                    switch request {
                    case .video(let item): await library.permanentlyDelete(item)
                    case .manga(let item):
                        do { try library.manga.purge([item.id], unlocked: library.trashUnlocked) }
                        catch { library.errorMessage = "删除失败，请重试。" }
                    case .online(let item): library.purgeOnline([item.id])
                    case .all: await library.emptyTrash()
                    }
                }
                confirmation = nil
            }
        } message: { Text($0.message) }
        .alert("操作未完成", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("知道了", role: .cancel) { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
        .safeAreaInset(edge: .bottom) {
            if let notice = library.notice {
                Text(notice).font(.footnote).foregroundStyle(NagiStyle.accent)
                    .padding(12).frame(maxWidth: .infinity).background(NagiStyle.surface)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { confirmation = nil }
        }
        .task(id: library.notice) {
            guard library.notice != nil else { return }
            do { try await Task.sleep(for: .seconds(3)); library.notice = nil } catch {}
        }
    }
}
