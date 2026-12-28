import AppKit
import SwiftUI

/// Put inside a ScrollView: keeps its end in view while `active`, as text streams in.
/// Scrolling up by hand stops it, scrolling back to the end resumes it, and a new `run` starts over.
/// Later, when something below (the suggested questions) takes some of its room, an end that was in view stays in view.
struct FollowScroll: NSViewRepresentable {
    var active: Bool
    /// Changes with each new answer.
    var run: Int

    func makeNSView(context: Context) -> FollowView { FollowView() }

    func updateNSView(_ v: FollowView, context: Context) {
        if v.run != run {
            v.run = run
            v.atEnd = true
        }
        if v.active && !active {
            // Let the last lines and the sources row lay out before letting go.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak v] in
                guard let v, v.run == run else { return }
                v.active = v.wantsActive
            }
        } else {
            v.active = active
        }
        v.wantsActive = active
        v.follow()
    }

    final class FollowView: NSView {
        var active = false
        var wantsActive = false
        var atEnd = true
        var run = 0
        private var observers: [NSObjectProtocol] = []
        /// The room the text had, to tell whether its end was in view before the room changed.
        private var room: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil, let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            func on(_ name: Notification.Name, _ object: NSView, _ run: @escaping @MainActor () -> Void) {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { _ in
                    MainActor.assumeIsolated { run() }
                })
            }
            doc.postsFrameChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            on(NSView.frameDidChangeNotification, doc) { [weak self] in self?.follow() }                  // more text
            on(NSView.frameDidChangeNotification, scroll.contentView) { [weak self] in self?.roomChanged() }   // less room
            room = scroll.contentView.bounds.height
            // Only the user's own scrolling posts these; ours doesn't.
            for name in [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
                on(name, scroll) { [weak self] in
                    guard let self else { return }
                    self.atEnd = self.distanceToEnd < 24
                }
            }
        }

        private var endY: CGFloat {
            guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return 0 }
            return doc.isFlipped ? max(0, doc.frame.height - scroll.contentView.bounds.height) : 0
        }

        private var distanceToEnd: CGFloat {
            guard let scroll = enclosingScrollView else { return 0 }
            return abs(endY - scroll.contentView.bounds.origin.y)
        }

        private func roomChanged() {
            guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            let before = room, now = scroll.contentView.bounds.height
            room = now
            // Only a follow-up's answer: the first one is read from the top.
            if !active, run > 1, now < before, doc.frame.height > now,
               doc.frame.height - before - scroll.contentView.bounds.origin.y < 24 { toEnd() } else { follow() }
        }

        func follow() {
            guard active, atEnd, enclosingScrollView != nil, distanceToEnd > 0.5 else { return }
            toEnd()
        }

        private func toEnd() {
            guard let scroll = enclosingScrollView else { return }
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: endY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}
