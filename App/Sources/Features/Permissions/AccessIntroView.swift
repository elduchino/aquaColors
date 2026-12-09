import SwiftUI

/// S03: объяснение перед системным диалогом доступа к «Фото».
struct AccessIntroView: View {
    let access: PhotoAccess

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 64, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("access.title")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("access.message")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button {
                Task { await access.request() }
            } label: {
                Text("access.allow").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("access.allow")
            Button {
                access.introDismissed = true
            } label: {
                Text("access.notNow").frame(maxWidth: .infinity, minHeight: 32)
            }
            .controlSize(.large)
            .accessibilityIdentifier("access.notNow")
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
    }
}
