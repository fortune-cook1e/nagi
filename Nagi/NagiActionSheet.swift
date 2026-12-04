import SwiftUI
import UIKit
import Observation

struct NagiAction: Identifiable {
    enum Placement { case primary, shortcut, row, destructive }
    let title: String
    let icon: NagiIcon
    var placement: Placement = .row
    var confirmation: String? = nil
    var enabled = true
    let perform: () -> Void
    var id: String { title }
}

/// Shared visual and dismissal boundary for content and management menus.
struct NagiActionSheet: View {
    let title: String
    var subtitle: String = ""
    let icon: NagiIcon
    let actions: [NagiAction]
    var showsTitle = true
    let onClose: () -> Void
    let onSelect: (NagiAction) -> Void
    @State private var confirming: NagiAction?

    var height: CGFloat {
        let primary = actions.contains { $0.placement == .primary } ? 66.0 : 0
        let shortcuts = ceil(Double(actions.filter { $0.placement == .shortcut }.count) / 4) * 92
        let rows = Double(actions.filter { $0.placement == .row || $0.placement == .destructive }.count) * 55
        return max(180, (showsTitle ? 88 : 44) + primary + shortcuts + rows)
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Capsule().fill(NagiStyle.secondary.opacity(0.35)).frame(width: 32, height: 4).padding(.bottom, 6)
                if showsTitle {
                    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 8)
                }
                if let confirming {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(confirming.title + "？").font(.title3.weight(.semibold))
                        Text(confirming.confirmation ?? "").font(.subheadline).foregroundStyle(NagiStyle.secondary)
                        HStack(spacing: 10) {
                            Button("取消") { self.confirming = nil }
                                .frame(maxWidth: .infinity, minHeight: 52).background(NagiStyle.surfaceSecondary, in: RoundedRectangle(cornerRadius: 16))
                            Button(confirming.title) { onSelect(confirming) }
                                .frame(maxWidth: .infinity, minHeight: 52).background(Color(red: 0.65, green: 0.25, blue: 0.26), in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.white)
                        }.font(.subheadline.weight(.medium))
                    }
                } else {
                    ForEach(actions.filter { $0.placement == .primary }) { action in
                        Button { select(action) } label: {
                            HStack(spacing: 9) { NagiIconView(action.icon, size: 21); Text(action.title) }
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 54)
                                .background(NagiMood.coral.pillBackground, in: RoundedRectangle(cornerRadius: 18))
                        }.disabled(!action.enabled)
                    }
                    let shortcuts = actions.filter { $0.placement == .shortcut }
                    if !shortcuts.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                            ForEach(shortcuts) { action in
                                Button { select(action) } label: {
                                    VStack(spacing: 10) { NagiIconView(action.icon, size: 22); Text(action.title).font(.caption).lineLimit(2) }
                                        .frame(maxWidth: .infinity, minHeight: 80).contentShape(Rectangle())
                                }.disabled(!action.enabled)
                            }
                        }
                    }
                    ForEach(actions.filter { $0.placement == .row || $0.placement == .destructive }) { action in
                        VStack(spacing: 0) {
                            if action.placement == .destructive { Divider().padding(.bottom, 5) }
                            Button { select(action) } label: {
                                HStack(spacing: 13) {
                                    NagiIconView(action.icon, size: 22)
                                    Text(action.title).font(.subheadline)
                                    Spacer()
                                    if action.placement != .destructive { NagiIconView(.chevronRight, size: 13).foregroundStyle(NagiStyle.secondary) }
                                }.padding(.horizontal, 12).frame(minHeight: 50).contentShape(Rectangle())
                            }.disabled(!action.enabled)
                                .foregroundStyle(action.placement == .destructive ? Color.adaptive(light: UIColor(red: 0.68, green: 0.25, blue: 0.25, alpha: 1), dark: UIColor(red: 0.99, green: 0.65, blue: 0.65, alpha: 1)) : NagiStyle.primaryText)
                        }
                    }
                }
            }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 24)
        }
        .foregroundStyle(NagiStyle.primaryText).buttonStyle(NagiPressStyle())
        .background(NagiStyle.surface)
        .accessibilityAction(.escape, onClose)
    }
    private func select(_ action: NagiAction) {
        if action.confirmation != nil { confirming = action } else { onSelect(action) }
    }
}

fileprivate struct NagiActionRequest {
    let owner: UUID
    let title: String
    let subtitle: String
    let icon: NagiIcon
    let showsTitle: Bool
    let actions: [NagiAction]
    let allowed: () -> Bool
    let onClose: () -> Void
}

@MainActor @Observable final class NagiActionPresenter {
    fileprivate var request: NagiActionRequest?
    fileprivate var isPresented = false
    private var selected: NagiAction?
    func present(owner: UUID, title: String, subtitle: String, icon: NagiIcon, showsTitle: Bool,
                 actions: [NagiAction], allowed: @escaping () -> Bool, onClose: @escaping () -> Void) {
        guard request == nil else { onClose(); return }
        request = NagiActionRequest(owner: owner, title: title, subtitle: subtitle, icon: icon, showsTitle: showsTitle,
            actions: actions, allowed: allowed, onClose: onClose)
        selected = nil; isPresented = true
    }
    func select(_ action: NagiAction) {
        guard isPresented, action.enabled else { return }
        selected = action; isPresented = false
    }
    func dismiss(owner: UUID? = nil, invalidate: Bool = false) {
        guard owner == nil || request?.owner == owner else { return }
        if invalidate { selected = nil }
        isPresented = false
    }
    func finish() {
        let current = request, action = selected
        request = nil; selected = nil; isPresented = false
        current?.onClose()
        guard current?.allowed() == true else { return }
        action?.perform()
    }
}

struct NagiActionHost: View {
    let presenter: NagiActionPresenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        Group {
            if let request = presenter.request {
                let panel = NagiActionSheet(title: request.title, subtitle: request.subtitle, icon: request.icon,
                    actions: request.actions, showsTitle: request.showsTitle,
                    onClose: { presenter.dismiss() }, onSelect: presenter.select)
                NagiActionPresentation(isPresented: Binding(get: { presenter.isPresented }, set: {
                    if !$0 { presenter.dismiss() }
                }), panel: panel, reduceMotion: reduceMotion, onDismiss: presenter.finish)
            }
        }.frame(width: 0, height: 0)
        .onChange(of: scenePhase) { _, phase in if phase != .active { presenter.dismiss(invalidate: true) } }
    }
}

private struct NagiActionsModifier: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Environment(NagiActionPresenter.self) private var presenter
    @Binding var isPresented: Bool
    let title: String
    let subtitle: String
    let icon: NagiIcon
    let isPrivate: Bool
    let showsTitle: Bool
    let actions: [NagiAction]
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, visible in
                if visible {
                    let generation = library.vault.generation
                    presenter.present(owner: owner, title: title, subtitle: subtitle, icon: icon, showsTitle: showsTitle,
                        actions: actions, allowed: { !isPrivate || (library.vault.isUnlocked && generation == library.vault.generation) },
                        onClose: { isPresented = false })
                } else { presenter.dismiss(owner: owner) }
            }
            .onChange(of: library.vault.generation) { _, _ in
                if isPrivate { presenter.dismiss(owner: owner, invalidate: true) }
            }
            .onDisappear { presenter.dismiss(owner: owner, invalidate: true) }
    }
}

extension View {
    func nagiActions(isPresented: Binding<Bool>, title: String, subtitle: String = "", icon: NagiIcon,
                     isPrivate: Bool = false, showsTitle: Bool = true, actions: [NagiAction]) -> some View {
        modifier(NagiActionsModifier(isPresented: isPresented, title: title, subtitle: subtitle,
                                    icon: icon, isPrivate: isPrivate, showsTitle: showsTitle, actions: actions))
    }
}

/// Presents above the current screen without relying on a sheet attached to a recycled card.
private struct NagiActionPresentation: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let panel: NagiActionSheet
    let reduceMotion: Bool
    let onDismiss: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> Anchor {
        let controller = Anchor()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        controller.onAppear = { [weak coordinator = context.coordinator, weak controller] in
            if let controller { coordinator?.synchronize(from: controller) }
        }
        return controller
    }
    func updateUIViewController(_ controller: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.binding = $isPresented
        coordinator.panel = panel
        coordinator.reduceMotion = reduceMotion
        coordinator.onDismiss = onDismiss
        coordinator.synchronize(from: controller)
    }
    static func dismantleUIViewController(_ controller: Anchor, coordinator: Coordinator) {
        coordinator.onDismiss = nil
        coordinator.host?.dismiss(animated: false)
    }
    final class Anchor: UIViewController {
        var onAppear: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); onAppear?() }
    }
    final class Coordinator: NSObject, UIViewControllerTransitioningDelegate {
        var binding: Binding<Bool>?
        var panel: NagiActionSheet?
        var host: UIHostingController<NagiActionSheet>?
        var reduceMotion = false
        var onDismiss: (() -> Void)?
        var dismissing = false
        func synchronize(from anchor: Anchor) {
            guard let binding else { return }
            if binding.wrappedValue {
                if let host, let panel {
                    host.rootView = panel
                    host.preferredContentSize.height = panel.height
                    return
                }
                guard let panel, var presenter = anchor.view.window?.rootViewController else { return }
                while let presented = presenter.presentedViewController { presenter = presented }
                guard !presenter.isBeingDismissed else { return }
                let controller = UIHostingController(rootView: panel)
                controller.preferredContentSize.height = panel.height
                controller.modalPresentationStyle = .custom
                controller.transitioningDelegate = self
                controller.view.backgroundColor = .clear
                controller.view.accessibilityViewIsModal = true
                host = controller
                presenter.present(controller, animated: true) { [weak self, weak anchor] in
                    if let anchor { self?.synchronize(from: anchor) }
                }
            } else if let host, !dismissing, !host.isBeingPresented {
                dismissing = true
                host.dismiss(animated: true) { [weak self] in
                    guard let self else { return }
                    self.host = nil; self.dismissing = false
                    self.onDismiss?()
                }
            }
        }
        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
            ActionPresentationController(presentedViewController: presented, presenting: presenting, onCancel: { [weak self] in self?.binding?.wrappedValue = false })
        }
        func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? { ActionAnimator(presenting: true, reduceMotion: reduceMotion) }
        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? { ActionAnimator(presenting: false, reduceMotion: reduceMotion) }
    }
}

private final class ActionPresentationController: UIPresentationController {
    private let scrim = UIControl()
    private let onCancel: () -> Void
    init(presentedViewController: UIViewController, presenting: UIViewController?, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        super.init(presentedViewController: presentedViewController, presenting: presenting)
        scrim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        scrim.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        scrim.isAccessibilityElement = true
        scrim.accessibilityLabel = "关闭菜单"
        scrim.accessibilityTraits = .button
    }
    @objc private func cancel() { onCancel() }
    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let height = min(presentedViewController.preferredContentSize.height + containerView.safeAreaInsets.bottom, containerView.bounds.height - containerView.safeAreaInsets.top - 24)
        return CGRect(x: 0, y: containerView.bounds.height - height, width: containerView.bounds.width, height: height)
    }
    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        scrim.frame = containerView.bounds; scrim.alpha = 0
        containerView.insertSubview(scrim, at: 0)
        presentedView?.layer.cornerRadius = 30
        presentedView?.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        presentedView?.clipsToBounds = true
        if let transition = presentedViewController.transitionCoordinator { transition.animate { _ in self.scrim.alpha = 1 } }
        else { scrim.alpha = 1 }
    }
    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate { _ in self.scrim.alpha = 0 }
    }
    override func containerViewWillLayoutSubviews() { scrim.frame = containerView?.bounds ?? .zero; presentedView?.frame = frameOfPresentedViewInContainerView }
    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) { containerView?.setNeedsLayout() }
    override func dismissalTransitionDidEnd(_ completed: Bool) { if completed { scrim.removeFromSuperview() } }
}

private final class ActionAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let presenting: Bool
    let reduceMotion: Bool
    init(presenting: Bool, reduceMotion: Bool) { self.presenting = presenting; self.reduceMotion = reduceMotion }
    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval { reduceMotion ? 0.15 : 0.26 }
    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let controller = context.viewController(forKey: presenting ? .to : .from), let view = context.view(forKey: presenting ? .to : .from) else { context.completeTransition(false); return }
        let final = presenting ? context.finalFrame(for: controller) : view.frame
        if presenting {
            context.containerView.addSubview(view)
            view.frame = reduceMotion ? final : final.offsetBy(dx: 0, dy: final.height)
            view.alpha = reduceMotion ? 0 : 1
        }
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveEaseOut]) {
            if self.reduceMotion { view.alpha = self.presenting ? 1 : 0 }
            else { view.frame = self.presenting ? final : final.offsetBy(dx: 0, dy: final.height) }
        } completion: { _ in context.completeTransition(!context.transitionWasCancelled) }
    }
}
