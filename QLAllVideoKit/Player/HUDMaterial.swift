import AppKit
import SwiftUI

/// The dark vibrant panel the transport bar and the info capsule sit on.
///
/// `.hudWindow` is the material AVKit's own floating controls use, so a QLAll
/// preview reads as part of the system rather than as a web page pretending to
/// be one. It stays lit while the window is inactive — a Quick Look panel very
/// often is not key.
struct HUDMaterial: NSViewRepresentable {

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
    }
}

extension View {
    /// Wraps the receiver in the HUD panel treatment: vibrant dark material, a
    /// hairline edge to keep it off a bright frame, and a soft drop shadow.
    func hudPanel(cornerRadius: CGFloat = 10) -> some View {
        background(HUDMaterial())
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
    }
}
