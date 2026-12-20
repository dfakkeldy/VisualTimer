import SwiftUI

/// The offer to resume a session that ended while the app was away: what
/// ended, where it stopped, Resume and Dismiss. No logic of its own.
struct AwayEndedCard: View {
    let title: String
    let place: String
    let onResume: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Theme.AwayEnd.ended(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ColorValue.textPrimary)
                    .lineLimit(1)
                Text(Theme.AwayEnd.stoppedAt(place))
                    .font(.caption)
                    .foregroundStyle(Theme.ColorValue.textSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)

            GlassCapsuleButton(title: Theme.AwayEnd.resume, systemImage: Theme.AwayEnd.resumeSymbol,
                               prominent: true, action: onResume)
                .accessibilityIdentifier("awayEnded.resume")
            GlassIconButton(systemImage: Theme.AwayEnd.dismissSymbol, label: Theme.AwayEnd.dismiss,
                            size: 36, action: onDismiss)
                .accessibilityIdentifier("awayEnded.dismiss")
        }
    }
}
