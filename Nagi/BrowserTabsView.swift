import SwiftUI

struct BrowserTabsView: View {
    let tabs: BrowserTabsModel
    let library: LibraryModel
    var onOpenVideos: () -> Void = {}
    var onPlaySavedVideo: (UUID) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardScale: CGFloat = 1
    @State private var cardRadius: CGFloat = 0
    @State private var isAddingTab = false
    @State private var addingAfterOverview = false
    @State private var newTabTask: Task<Void, Never>?
    @State private var tabTransitionID: UUID?

    var body: some View {
        GeometryReader { geometry in
        ZStack {
            if let page = tabs.current {
                BrowserTabPage(browser: page, tabs: tabs, library: library, onNewTab: requestNewTab, onOpenVideos: onOpenVideos, onPlaySavedVideo: onPlaySavedVideo, bottomPadding: BrowserToolbarLayout.bottomPadding(safeArea: geometry.safeAreaInsets.bottom))
                    .id(tabs.session.selectedID)
                    .transition(reduceMotion ? .opacity : .identity)
            } else { NagiStyle.background }
        }
        .background(NagiStyle.background)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .scaleEffect(cardScale)
        .shadow(color: .black.opacity(isAddingTab ? 0.24 : 0), radius: 18, y: 8)
        .background(NagiStyle.background.ignoresSafeArea(edges: .bottom))
        .allowsHitTesting(!isAddingTab)
        .safeAreaInset(edge: .top, spacing: 0) { downloadStatus }
        .ignoresSafeArea(.container, edges: .bottom)
        }
        .onDisappear {
            newTabTask?.cancel()
            newTabTask = nil
            tabTransitionID = nil
            resetTabTransition()
        }
        .task(id: tabs.current?.isLoading) {
            guard tabs.current?.isLoading == false else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            tabs.capturePreview()
        }
        .fullScreenCover(isPresented: Binding(get: { tabs.showingOverview }, set: { if !$0 { tabs.dismissOverview() } }), onDismiss: {
            guard addingAfterOverview else { return }
            addingAfterOverview = false
            animateNewTab(fromOverview: true)
        }) {
            BrowserTabsOverview(tabs: tabs, onNewTab: requestNewTab)
        }
        .alert("浏览器", isPresented: Binding(get: { !tabs.showingOverview && (tabs.notice != nil || tabs.session.errorMessage != nil) }, set: {
            if !$0 { tabs.notice = nil; tabs.session.errorMessage = nil }
        })) {
            Button("知道了", role: .cancel) { tabs.notice = nil; tabs.session.errorMessage = nil }
        } message: { Text(tabs.notice ?? tabs.session.errorMessage ?? "") }
    }

    private func requestNewTab() {
        guard !isAddingTab, !addingAfterOverview else { return }
        guard tabs.canAddTab else { tabs.add(); return }
        if tabs.showingOverview {
            // Start only after UIKit has finished dismissing the overview.
            addingAfterOverview = true
            tabs.dismissOverview()
        } else { animateNewTab() }
    }

    private func animateNewTab(fromOverview: Bool = false) {
        guard tabs.canAddTab else { tabs.add(); return }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.15)) { tabs.add() }
            return
        }
        isAddingTab = true
        let transitionID = UUID()
        tabTransitionID = transitionID
        newTabTask = Task { @MainActor in
            do {
                if fromOverview {
                    cardScale = 0.86
                    cardRadius = 26
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        cardScale = 0.86
                        cardRadius = 26
                    }
                    try await Task.sleep(for: .milliseconds(160))
                }
                try Task.checkCancellation()
                // Replace the page while it is a card; do not slide or crossfade two live web views.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { tabs.add() }
                try await Task.sleep(for: .milliseconds(60))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                    cardScale = 1
                    cardRadius = 0
                }
                try await Task.sleep(for: .milliseconds(320))
            } catch { }
            guard tabTransitionID == transitionID else { return }
            resetTabTransition()
            tabTransitionID = nil
            newTabTask = nil
        }
    }

    private func resetTabTransition() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cardScale = 1
            cardRadius = 0
            isAddingTab = false
        }
    }

    @ViewBuilder private var downloadStatus: some View {
        if let status = tabs.downloads.status {
            HStack(spacing: 12) {
                NagiIconView(tabs.downloads.isActive ? .circleArrowDown : .info, size: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(status).font(.footnote).lineLimit(1)
                    if tabs.downloads.isActive {
                        if let progress = tabs.downloads.progress { ProgressView(value: progress).tint(NagiStyle.accent) }
                        else { ProgressView().controlSize(.small).tint(NagiStyle.accent) }
                        downloadMetrics
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !tabs.downloads.isSaving {
                    Button {
                        if tabs.downloads.isActive { tabs.downloads.cancel() }
                        else { tabs.downloads.dismissStatus() }
                    } label: { NagiIconView(.close).frame(width: 44, height: 44) }
                    .accessibilityLabel(tabs.downloads.isActive ? "取消下载" : "关闭下载提示")
                }
            }
            .foregroundStyle(NagiStyle.primaryText).padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 6)
            .background(NagiStyle.surface)
            .task(id: status) {
                guard !tabs.downloads.isActive else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                tabs.downloads.dismissStatus()
            }
        }
    }

    private var downloadMetrics: some View {
        let transfer = tabs.downloads.transfer
        let sizeText = transfer.sizeText
        let speedText = transfer.speedText
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(sizeText).fixedSize()
                Spacer(minLength: 0)
                if !tabs.downloads.isSaving { Text(speedText).fixedSize() }
                if let percentage = transfer.percentage { Text("\(percentage)%").fixedSize() }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(sizeText)
                HStack(spacing: 10) {
                    if !tabs.downloads.isSaving { Text(speedText) }
                    if let percentage = transfer.percentage { Text("\(percentage)%") }
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(NagiStyle.secondary)
    }
}

private struct BrowserTabPage: View {
    let browser: BrowserModel
    let tabs: BrowserTabsModel
    let library: LibraryModel
    let onNewTab: () -> Void
    let onOpenVideos: () -> Void
    let onPlaySavedVideo: (UUID) -> Void
    let bottomPadding: CGFloat

    var body: some View {
        BrowserView(browser: browser, onlineVideos: library.online, tabCount: tabs.session.tabs.count, onOpenFromHome: tabs.openFromHome, onNewTab: onNewTab, onShowTabs: tabs.showOverview, onOpenVideos: onOpenVideos, hasPlayback: library.miniPlayer != nil, bottomPadding: bottomPadding)
            .onAppear { browser.onPlaySavedVideo = onPlaySavedVideo }
            .onDisappear { browser.onPlaySavedVideo = nil }
            .fullScreenCover(item: Binding(get: { browser.nativeSession }, set: { browser.nativeSession = $0 }),
                             onDismiss: { browser.finishNativePlayback() }) { session in
                PlaybackView(webSession: session, library: library, updateOnlineID: browser.updatingOnlineVideoID) { position, failed in
                    browser.recordNativeExit(position: position, failed: failed)
                }
            }
    }
}

private struct BrowserTabsOverview: View {
    let tabs: BrowserTabsModel
    let onNewTab: () -> Void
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
            Button(action: onNewTab) {
                NagiIconView(.plus, size: 26)
                    .frame(width: 56, height: 56)
                    .foregroundStyle(NagiStyle.background)
                    .background(NagiStyle.accent, in: Circle())
                    .shadow(color: NagiStyle.accent.opacity(0.16), radius: 10, y: 4)
            }
            .accessibilityLabel("新建标签页")
            .padding(.top, 12).padding(.bottom, 16)
        }
        .background(NagiStyle.background)
        .foregroundStyle(NagiStyle.primaryText)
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
                        NagiIconView(tab.url == nil ? .house : .globe, size: 12)
                            .foregroundStyle(NagiStyle.secondary)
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
                                ZStack {
                                    NagiMood.blue.softGradient
                                    NagiIconView(tab.url == nil ? .house : .globe, size: 28)
                                        .foregroundStyle(NagiMood.blue.accent)
                                }
                            }
                        }
                        .clipped()
                }
                .background(NagiStyle.surface)
                .clipShape(NagiShape.card(22))
                .overlay {
                    NagiShape.card(22)
                        .strokeBorder(tab.id == tabs.session.selectedID ? NagiMood.blue.accent : NagiStyle.hairline, lineWidth: tab.id == tabs.session.selectedID ? 2 : 1)
                }
                .shadow(color: NagiStyle.shadow, radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换到\(tab.displayTitle)")
            .accessibilityAddTraits(tab.id == tabs.session.selectedID ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                Button { tabs.close(tab.id) } label: {
                    NagiIconView(.close, size: 12).foregroundStyle(NagiStyle.secondary)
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
