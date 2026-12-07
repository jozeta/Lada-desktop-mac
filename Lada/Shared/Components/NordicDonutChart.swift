import SwiftUI
import Charts

/// A hollow pie chart with a value in the middle and a legend beside it (dashboard disk style).
public struct NordicDonutChart: View {
    public struct Slice: Identifiable, Equatable {
        public var id: String { label }
        public let label: String
        public let bytes: Int64
        public let color: Color

        public init(label: String, bytes: Int64, color: Color) {
            self.label = label
            self.bytes = bytes
            self.color = color
        }
    }

    let slices: [Slice]
    let centerValue: String
    let centerCaption: String
    let title: String
    let size: CGFloat

    public init(slices: [Slice], centerValue: String, centerCaption: String, title: String, size: CGFloat = 110) {
        self.slices = slices
        self.centerValue = centerValue
        self.centerCaption = centerCaption
        self.title = title
        self.size = size
    }

    public var body: some View {
        HStack(alignment: .center, spacing: NordicTheme.Spacing.l) {
            Chart(slices) { slice in
                SectorMark(
                    angle: .value("Bytes", max(slice.bytes, 0)),
                    innerRadius: .ratio(NordicTheme.ChartStyle.ringInnerRatio),
                    angularInset: 1.5
                )
                .cornerRadius(4)
                .foregroundStyle(slice.color)
            }
            .chartLegend(.hidden)
            .frame(width: size, height: size)
            // The chart style's faint track behind the ring, like the grid behind a line.
            .background {
                Circle()
                    .stroke(NordicTheme.ChartStyle.track, lineWidth: size * (1 - NordicTheme.ChartStyle.ringInnerRatio) / 2)
                    .padding(size * (1 - NordicTheme.ChartStyle.ringInnerRatio) / 4)
            }
            .overlay {
                VStack(spacing: 1) {
                    Text(centerValue)
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(NordicTheme.primaryText)
                    Text(centerCaption)
                        .font(.system(size: 11))
                        .foregroundStyle(NordicTheme.secondaryText)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title): " + slices.map { "\($0.label) \(NordicFormat.bytes(fromByteCount: $0.bytes, countStyle: .file))" }.joined(separator: ", "))

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                ForEach(slices) { slice in
                    HStack(spacing: 6) {
                        Capsule().fill(slice.color).frame(width: 10, height: 3)
                        Text(slice.label)
                            .font(.system(size: 12))
                            .foregroundStyle(NordicTheme.primaryText)
                        Spacer()
                        Text(NordicFormat.bytes(fromByteCount: slice.bytes, countStyle: .file))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(NordicTheme.secondaryText)
                    }
                }
            }
        }
    }
}
