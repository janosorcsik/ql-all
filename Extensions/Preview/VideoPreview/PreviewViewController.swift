import AppKit
import QLAllKit
import QLAllVideoKit
import Quartz
import SwiftUI
import VidCore

/// Video preview.
///
/// This is the VidPreview player, ported over wholesale: VidCore for every
/// container, one SwiftUI overlay, no AVFoundation lane. The dual-lane renderer
/// this replaces switched between `AVPlayerView` and `VidPlayer` per file, which
/// meant two sets of transport controls, two lifecycles and two sets of bugs for
/// no visible benefit — the native lane almost never ran, because the formats it
/// could handle are the ones the system's own generator wins outright.
///
/// It deliberately does not go through `PreviewHostController`. That base class
/// is built around a synchronous `PreviewRenderer` that hands back a finished
/// view, which does not fit a player: the view has to exist before the file has
/// loaded, and it has to be told when the panel goes away.
///
/// **Teardown is the part worth reading.** VidPreview's own controller only ever
/// called `pause()` when the window was occluded, and did the real cleanup in
/// `deinit` — which Quick Look does not reliably call, because it caches and
/// reuses preview controllers. That is exactly the "audio keeps playing after you
/// close the panel" bug. Here every dismissal path that means *gone* calls the
/// full synchronous close, and only the reversible one (occlusion) pauses.
final class PreviewViewController: NSViewController, QLPreviewingController {

    private var hostingView: NSHostingView<QuickLookPlayerView>?
    private var viewModel: QuickLookViewModel?

    private var occlusionObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?

    private var isRegistered = false
    private var isReleased = false
    private var hasAutoplayed = false

    private let log = QLAllLog.preview(.video)

    override var nibName: NSNib.Name? { nil }

    // MARK: - View

    override func loadView() {
        let container = WindowAwareView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.onWindowChange = { [weak self] window in
            self?.windowChanged(to: window)
        }
        view = container
    }

    deinit {
        // Not `releasePlayback()` — that is main-actor isolated and this is not.
        // The observers are dropped by the notification centre with the object.
        viewModel?.cleanupSync()
    }

    // MARK: - QLPreviewingController

    func preparePreviewOfFile(at url: URL) async throws {
        // `.ts` resolves to a transport-stream UTI, so every TypeScript file in a
        // project arrives here. Sniff for the sync byte and hand the rest back.
        try TransportStreamGuard.check(url)

        hasAutoplayed = false
        isReleased = false

        // The process is reused across files. Whatever was playing must stop
        // before we build the next one, or two decoders run at once.
        teardownExistingPreview()

        let model = QuickLookViewModel(url: url)
        viewModel = model

        let hosting = NSHostingView(rootView: QuickLookPlayerView(viewModel: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.black.cgColor
        view.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingView = hosting

        await model.loadVideo()

        // The panel can be dismissed while the header probe is running. Do not
        // start a decoder nobody is going to watch.
        guard !Task.isCancelled, !isReleased else {
            releasePlayback()
            return
        }

        updatePreferredContentSize()
        registerIfNeeded()
        startPlaybackIfViewportAllows()

        log.debug("prepared \(url.lastPathComponent, privacy: .public)")
    }

    // MARK: - Lifecycle

    override func viewDidAppear() {
        super.viewDidAppear()
        registerIfNeeded()
        observeWindow(view.window)
        if view.window?.occlusionState.contains(.visible) == true {
            becameActive()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        // The panel is gone. Not paused — gone.
        releasePlayback()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Quick Look hands us a tiny frame first and resizes afterwards, so the
        // autoplay gate has to be re-checked as the panel settles.
        if !hasAutoplayed { startPlaybackIfViewportAllows() }
    }

    private func windowChanged(to window: NSWindow?) {
        observeWindow(window)
        if window == nil {
            releasePlayback()
        }
    }

    // MARK: - Window observation

    /// Re-registers both observers whenever the hosting window changes.
    ///
    /// VidPreview captured the occlusion observer once, in `viewDidAppear`, bound
    /// to whatever window happened to exist then. Re-host the controller and the
    /// observer is silently pointed at a dead window and never fires again.
    private func observeWindow(_ window: NSWindow?) {
        guard window !== observedWindow else { return }
        removeWindowObservers()
        observedWindow = window
        guard let window else { return }

        let centre = NotificationCenter.default
        occlusionObserver = centre.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.occlusionChanged() }
        }

        // Fires synchronously before the window tears down, which is earlier and
        // far more reliable than waiting for `viewDidDisappear` on a panel that
        // may be ordered out rather than closed.
        closeObserver = centre.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releasePlayback() }
        }
    }

    private func removeWindowObservers() {
        let centre = NotificationCenter.default
        if let occlusionObserver { centre.removeObserver(occlusionObserver) }
        if let closeObserver { centre.removeObserver(closeObserver) }
        occlusionObserver = nil
        closeObserver = nil
    }

    private func occlusionChanged() {
        guard let window = view.window else { return }
        if window.occlusionState.contains(.visible) {
            becameActive()
        } else {
            // Reversible: the user switched Space or covered the panel. Keep the
            // decoder warm so coming back resumes instantly.
            viewModel?.pause()
        }
    }

    private func becameActive() {
        guard !isReleased else { return }
        registerIfNeeded()
        PreviewRegistry.shared.releaseAll(except: self)

        guard let model = viewModel, !model.isPlaying, !model.userManuallyPaused else { return }
        startPlaybackIfViewportAllows()
    }

    // MARK: - Autoplay

    /// Do not autoplay in the Finder sidebar or a column preview.
    ///
    /// The heuristic is the video's own size: if the panel is less than half the
    /// natural dimensions in either axis, it is an icon, not a player.
    private func startPlaybackIfViewportAllows() {
        guard !isReleased, let model = viewModel, !model.userManuallyPaused else { return }
        guard let preferred = preferredSize() else { return }
        let bounds = view.bounds.size
        guard bounds.width >= preferred.width * 0.5,
              bounds.height >= preferred.height * 0.5
        else { return }

        hasAutoplayed = true
        model.play()
    }

    private func preferredSize() -> NSSize? {
        guard let info = viewModel?.videoInfo, info.width > 0, info.height > 0 else { return nil }

        var width = CGFloat(info.width)
        var height = CGFloat(info.height)
        let maxWidth: CGFloat = 1920
        let maxHeight: CGFloat = 1080

        if width > maxWidth {
            height *= maxWidth / width
            width = maxWidth
        }
        if height > maxHeight {
            width *= maxHeight / height
            height = maxHeight
        }
        return NSSize(width: width, height: height)
    }

    private func updatePreferredContentSize() {
        guard let size = preferredSize() else { return }
        preferredContentSize = size
    }

    // MARK: - Teardown

    private func registerIfNeeded() {
        guard !isRegistered, !isReleased else { return }
        PreviewRegistry.shared.register(self)
        isRegistered = true
    }

    private func teardownExistingPreview() {
        hostingView?.removeFromSuperview()
        hostingView = nil
        viewModel?.cleanupSync()
        viewModel = nil
    }
}

// MARK: - PreviewPlaybackParticipant

extension PreviewViewController: PreviewPlaybackParticipant {

    func suspendPlayback() {
        viewModel?.pause()
    }

    /// Idempotent, and it really does release: decoder, audio engine, packet
    /// queue, display link. `pause()` releases none of those, which is why a
    /// paused preview could still be heard.
    func releasePlayback() {
        guard !isReleased else { return }
        isReleased = true
        removeWindowObservers()
        observedWindow = nil
        if isRegistered {
            PreviewRegistry.shared.unregister(self)
            isRegistered = false
        }
        viewModel?.cleanupSync()
    }
}

// MARK: - Container

/// Reports window changes upward.
///
/// `NSViewController` has no `viewDidMoveToWindow`, and `viewDidDisappear` is not
/// guaranteed for a panel that is ordered out rather than closed. The view knows.
private final class WindowAwareView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
