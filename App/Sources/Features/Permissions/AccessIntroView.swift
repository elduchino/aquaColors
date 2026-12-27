import SwiftUI

/// S03: объяснение перед системным диалогом доступа к «Фото».
struct AccessIntroView: View {
    let access: PhotoAccess

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Spacer()
            ZStack {
                ViewfinderCorners()
                    .stroke(Palette.ink2, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 30))
                    .foregroundStyle(Palette.ink)
            }
            .frame(width: 72, height: 72)
            .padding(.bottom, Spacing.s)
            .accessibilityHidden(true)
            Text("access.title")
                .font(Typography.display())
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("access.message")
                .font(Typography.callout)
                .lineSpacing(3)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                Task { await access.request() }
            } label: {
                Text("access.allow")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("access.allow")
            Button {
                access.introDismissed = true
            } label: {
                Text("access.notNow")
            }
            .buttonStyle(.text)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("access.notNow")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.bottom, Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Palette.background)
    }
}
