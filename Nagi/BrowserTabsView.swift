import SwiftUI

struct BrowserTabsView: View {
    let tabs: BrowserTabsModel
    let library: LibraryModel

    var body: some View {
        Group {
            if let page = tabs.current {
                BrowserTabPage(browser: page, tabs: tabs, library: library)
                    .id(tabs.session.selectedID)
            } else { NagiStyle.background }
        }
        .fullScreenCover(isPresented: Binding(get: { tabs.showingOverview }, set: { if !$0 { tabs.dismissOverview() } })) {
            BrowserTabsOverview(tabs: tabs)
        }
        .alert("浏览器", isPresented: Binding(get: { !tabs.showingOverview && (tabs.notice != nil || tabs.session.errorMessage != nil) }, set: {
            if !$0 { tabs.notice = nil; tabs.session.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { tabs.notice = nil; tabs.session.errorMessage = nil }
        } message: { Text(tabs.notice ?? tabs.session.errorMessage ?? "") }
    }
}

private struct BrowserTabPage: View {
    let browser: BrowserModel
    let tabs: BrowserTabsModel
    let library: LibraryModel

    var body: some View {
        BrowserView(browser: browser, tabCount: tabs.session.tabs.count, onShowTabs: tabs.showOverview)
            .fullScreenCover(item: Binding(get: { browser.nativeSession }, set: { browser.nativeSession = $0 }),
                             onDismiss: { browser.finishNativePlayback() }) { session in
                PlaybackView(webSession: session, library: library) { position, failed in
                    browser.recordNativeExit(position: position, failed: failed)
                }
            }
    }
}

private struct BrowserTabsOverview: View {
    let tabs: BrowserTabsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(tabs.session.tabs.count) 个标签页").font(.title2.weight(.semibold))
                Spacer()
                Button("完成", action: tabs.dismissOverview)
                    .frame(minWidth: 44, minHeight: 44).foregroundStyle(NagiStyle.accent)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 20) {
                    ForEach(tabs.session.tabs) { tab in tabCard(tab) }
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
            Button(action: tabs.add) {
                Image(systemName: "plus").font(.system(size: 26, weight: .medium))
                    .frame(width: 56, height: 56)
                    .foregroundStyle(NagiStyle.background)
                    .background(NagiStyle.accent, in: Circle())
                    .shadow(color: NagiStyle.accent.opacity(0.16), radius: 10, y: 4)
            }
            .accessibilityLabel("新建标签页")
            .padding(.top, 12).padding(.bottom, 16)
        }
        .background(NagiStyle.background)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tabs.session.tabs.map(\.id))
        .alert("浏览器", isPresented: Binding(get: { tabs.notice != nil || tabs.session.errorMessage != nil }, set: { if !$0 { tabs.notice = nil; tabs.session.errorMessage = nil } })) {
            Button("知道了", role: .cancel) { tabs.notice = nil; tabs.session.errorMessage = nil }
        } message: { Text(tabs.notice ?? tabs.session.errorMessage ?? "") }
    }

    private func tabCard(_ tab: BrowserTab) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { tabs.select(tab.id) } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: tab.url == nil ? "house" : "globe")
                            .font(.caption).foregroundStyle(NagiStyle.secondary)
                        Text(tab.displayTitle).font(.caption).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12).padding(.trailing, 40).frame(height: 44)
                    Color.clear
                        .aspectRatio(1.1, contentMode: .fit)
                        .overlay {
                            if let image = tabs.previews[tab.id] {
                                GeometryReader { geometry in
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                                }
                            } else {
                                Image(systemName: tab.url == nil ? "house" : "globe")
                                    .font(.title).foregroundStyle(NagiStyle.secondary.opacity(0.5))
                            }
                        }
                        .clipped()
                }
                .background(NagiStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(tab.id == tabs.session.selectedID ? NagiStyle.accent : .clear, lineWidth: 2)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换到\(tab.displayTitle)")
            .accessibilityAddTraits(tab.id == tabs.session.selectedID ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                Button { tabs.close(tab.id) } label: {
                    Image(systemName: "xmark").font(.caption).foregroundStyle(NagiStyle.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭\(tab.displayTitle)")
            }
            Text(tab.url?.host ?? "新标签页")
                .font(.caption2).foregroundStyle(NagiStyle.secondary).lineLimit(1)
                .padding(.horizontal, 4)
        }
    }
}
