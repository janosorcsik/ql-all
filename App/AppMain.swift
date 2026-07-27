import QLAllKit
import SwiftUI

/// The host application exists for three reasons, none of which is being an app:
///
/// 1. It is the bundle LaunchServices reads `UTImportedTypeDeclarations` from.
/// 2. It carries the Quick Look extensions in `Contents/PlugIns`.
/// 3. Launching it once registers those extensions with `pluginkit`.
///
/// So the UI is deliberately a status board, not a document app.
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
                ForEach(PreviewGroup.allCases, id: \.self) { group in
                    HStack(spacing: 8) {
                        Image(systemName: group.isImplemented
                              ? "checkmark.circle.fill"
                              : "circle.dotted")
                            .foregroundStyle(group.isImplemented ? .green : .secondary)
                            .frame(width: 16)
                        Text(group.displayName)
                        Spacer()
                        Text(group.isImplemented ? "installed" : "planned")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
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
