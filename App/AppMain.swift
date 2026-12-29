import QLAllKit
import SwiftUI

/// Exists to carry the UTI declarations and the extensions; launching it once
/// registers them with `pluginkit`.
@main
struct QLAllApp: App {
    var body: some Scene {
        Window("QLAll", id: "main") {
            StatusView()
        }
        .windowResizability(.contentSize)
    }
}

private struct StatusView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("QLAll")
                    .font(.title2.weight(.semibold))
                Text("Quick Look previews and thumbnails, rendered natively.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                // Not a status: a sandboxed app cannot ask pluginkit what is enabled.
                ForEach(PreviewGroup.allCases, id: \.self) { group in
                    HStack(spacing: 8) {
                        Image(systemName: group.symbol)
                            .imageScale(.medium)
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        Text(group.displayName)
                    }
                }
            }

            Divider()

            Text("Enable or disable individual groups in System Settings › General › "
                 + "Login Items & Extensions › Quick Look.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 380)
    }
}
