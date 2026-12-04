import SwiftUI
import UIKit

struct WebVideoAnalysisView: View {
    let browser: BrowserModel
    let store: OnlineVideoStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(browser.sourceRefreshTitle == nil ? "网页视频" : "刷新来源").font(.headline)
                if let count = browser.videoAnalysis?.videos.count, count > 0 {
                    Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                }
                Spacer()
                Button { browser.refreshVideoAnalysis() } label: {
                    NagiIconView(.refresh).frame(width: 44, height: 44)
                }
                .accessibilityLabel("重新分析视频")
                .disabled(browser.videoAnalysis?.isScanning == true || browser.videoAnalysis?.busyID != nil)
                Button { browser.dismissVideoAnalysis() } label: {
                    NagiIconView(.close).frame(width: 44, height: 44)
                }.accessibilityLabel("关闭视频分析")
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, 12)
            if let analysis = browser.videoAnalysis {
                if let message = analysis.message, !analysis.videos.isEmpty {
                    Text(message).font(.caption).foregroundStyle(NagiStyle.secondary).padding(.horizontal, 20).padding(.bottom, 8)
                }
                if analysis.isScanning {
                    VStack(spacing: 14) {
                        ProgressView().tint(NagiStyle.accent)
                        Text("正在分析…").font(.subheadline).foregroundStyle(NagiStyle.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if analysis.videos.isEmpty {
                    VStack(spacing: 14) {
                        NagiIconView(.videoOff, size: 30).foregroundStyle(NagiStyle.secondary)
                        Text(analysis.message ?? "未发现可用的视频来源").font(.headline)
                        Text("请在网页启动目标视频后重新分析。")
                            .font(.subheadline).foregroundStyle(NagiStyle.secondary).multilineTextAlignment(.center)
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 18) {
                            ForEach(analysis.videos, id: \.id) { video in
                                WebVideoAnalysisRow(video: video, pageURL: analysis.pageURL,
                                    saved: isSaved(video, analysis: analysis), refreshing: browser.sourceRefreshTitle != nil,
                                    action: analysis.busyID == video.id ? analysis.action : nil,
                                    disabled: analysis.busyID != nil,
                                    error: analysis.errors[video.id]) { action, cover in
                                        browser.selectAnalyzedVideo(video.id, action: action, store: store, cover: cover)
                                    }
                            }
                        }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 28)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) { CollectionUndoView(); SavedVideoPromptView(browser: browser) } }
        .foregroundStyle(NagiStyle.primaryText)
        .background(NagiStyle.surface)
        .buttonStyle(.plain)
    }

    private func isSaved(_ video: WebVideoCandidate, analysis: WebVideoAnalysis) -> Bool {
        if analysis.savedIDs.contains(video.id) { return true }
        guard let url = video.nativeURL else { return false }
        return store.matching(page: analysis.pageURL, media: url, unlocked: false) != nil
    }
}

private struct WebVideoAnalysisRow: View {
    let video: WebVideoCandidate
    let pageURL: URL
    let saved: Bool
    let refreshing: Bool
    let action: WebVideoAction?
    let disabled: Bool
    let error: String?
    let select: (WebVideoAction, Data?) -> Void
    @State private var cover: Data?
    private var posterURL: URL? {
        guard let value = video.poster, let url = URL(string: value), BrowserAddress.isBrowsableURL(url) else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    ZStack {
                        Color.black.opacity(0.3)
                        if let cover, let image = UIImage(data: cover) {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else { NagiIconView(.video).foregroundStyle(NagiStyle.secondary) }
                    }
                    .frame(width: 88, height: 56).clipped()
                    if video.duration.isFinite && video.duration > 0 {
                        Text(NagiStyle.timestamp(video.duration)).font(.system(size: 10).monospacedDigit())
                            .padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3)).padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(video.title.isEmpty ? "网页视频" : video.title).font(.subheadline).lineLimit(2)
                    Text(URL(string: video.src)?.host ?? pageURL.host ?? "")
                        .font(.caption2).foregroundStyle(NagiStyle.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    if refreshing {
                        actionButton(.refresh, icon: .refresh, label: "选择\(video.title)刷新原收藏")
                    } else {
                        actionButton(.play, icon: .play, label: "原生播放：\(video.title)")
                        actionButton(saved ? .unsave : .save, icon: saved ? .starFill : .star,
                                     label: saved ? "取消收藏视频：\(video.title)" : "收藏视频：\(video.title)")
                    }
                }
            }
            if let reason = error ?? video.analysisRestriction {
                NagiIconLabel(title: reason, icon: .circleAlert, size: 13)
                    .font(.caption).foregroundStyle(NagiStyle.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: posterURL) {
            cover = nil
            guard let posterURL else { return }
            // Reuse the existing bounded, downsampled image loader. No video
            // assets are requested until the user selects a row.
            let data = await WebsiteIcon.download(posterURL)
            guard !Task.isCancelled, let data, let image = UIImage(data: data) else { return }
            cover = image.jpegData(compressionQuality: 0.55)
        }
    }

    private func actionButton(_ value: WebVideoAction, icon: NagiIcon, label: String) -> some View {
        Button { select(value, cover) } label: {
            Group {
                if action == value { ProgressView().tint(NagiStyle.accent) }
                else { NagiIconView(icon, size: 18) }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .foregroundStyle(value == .unsave && saved ? NagiStyle.accent : .white)
        .disabled(disabled || video.analysisRestriction != nil ||
                  (value == .save && saved) || (value == .unsave && !saved))
        .opacity(video.analysisRestriction == nil ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

struct SavedVideoPromptView: View {
    let browser: BrowserModel

    var body: some View {
        Group {
            if let prompt = browser.savedVideoPrompt {
                HStack {
                    Text("已收藏").font(.subheadline)
                    Spacer()
                    Button("播放") { browser.playSavedVideoPrompt(prompt.id) }
                        .font(.subheadline.weight(.medium)).foregroundStyle(NagiStyle.accent)
                        .frame(minWidth: 60, minHeight: 44)
                }
                .padding(.leading, 16).padding(.trailing, 4)
                .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("视频已收藏，可立即播放")
            }
        }
        .task(id: browser.savedVideoPrompt?.id) {
            guard let id = browser.savedVideoPrompt?.id else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            browser.dismissSavedVideoPrompt(id)
        }
    }
}
