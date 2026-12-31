import SwiftUI

struct RoomPresenceDetails: View {
    let readings: [SensorReading]
    var store: (any HomeStore)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Occupancy & Motion").font(.headline)
            ViewThatFits(in: .vertical) {
                sensorRows
                ScrollView { sensorRows }.frame(height: 300)
            }
        }
    }

    private var sensorRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(readings) { reading in
                VStack(alignment: .leading, spacing: 3) {
                    Label(reading.sensorName, systemImage: reading.systemImage)
                        .font(.subheadline.weight(.semibold))
                    Text("\(reading.kindName) · \(status(for: reading))")
                        .font(.caption)
                        .foregroundStyle(reading.accessoryReachable && reading.isOccupancyActive ? Theme.good : .secondary)
                }
                .accessibilityElement(children: .combine)
                if let accessory = reading.accessorySettings(in: readings, store: store) {
                    AccessorySettingsButton(accessory: accessory)
                }
            }
        }
    }

    private func status(for reading: SensorReading) -> String {
        guard reading.accessoryReachable else { return String(localized: "No Response") }
        return reading.value == nil ? String(localized: "Unknown") : reading.text
    }
}

/// Places views left to right and wraps to a new line when the next one doesn't fit.
struct RoomFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: size.width, height: size.height))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let ideal = subviews[index].sizeThatFits(.unspecified)
            let size = ideal.width > width
                ? subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
                : ideal
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty, needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
