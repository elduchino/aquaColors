import SwiftUI

/// Временный экран каркаса; на этапе 3 его заменит галерея (S06).
struct RootView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text(verbatim: AppInfo.displayName)
                .font(.title2.bold())
            Text("skeleton.message")
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

#Preview {
    RootView()
}
