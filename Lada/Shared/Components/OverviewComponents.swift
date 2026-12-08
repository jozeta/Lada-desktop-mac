import SwiftUI

/// One figure of an overview page's tile row: a small heading with an icon, the value, and a line
/// of detail. Used by Overview and VM Overview.
struct NordicMetricTile: View {
    let title: String
    let primaryValue: String
    let secondaryValue: String
    let icon: LadaIconKind
    let tone: OperationalBadgeTone

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title.uppercased())
                    .font(NordicTheme.sectionHeaderFont)
                    .foregroundStyle(NordicTheme.secondaryText)
                Spacer()
                LadaIcon(icon, size: 16)
                    .foregroundStyle(tone.color)
            }

            Text(primaryValue)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(NordicTheme.primaryText)
                .lineLimit(1)

            Text(secondaryValue)
                .font(NordicTheme.monoFontSmall)
                .foregroundStyle(NordicTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicSurface()
    }
}

/// One Activity event on an overview page: outcome dot, title, time and detail.
struct OverviewActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(event.outcome == .failure ? NordicTheme.statusRed : (event.outcome == .warning ? NordicTheme.statusAmber : NordicTheme.statusGreen))
                .frame(width: 7, height: 7)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(event.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(NordicTheme.primaryText)
                    Spacer()
                    Text(event.timestamp.formatted(date: .omitted, time: .standard))
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                }
                Text(event.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

extension View {
    /// The panel style of overview pages: padded, full width, on a Nordic surface.
    func overviewPanel() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nordicSurface()
    }
}
