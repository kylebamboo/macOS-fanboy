import AppKit
import FanboyCore

/// Renders a crisp, fixed-width template NSImage for the macOS Menu Bar so the status item
/// NEVER expands or shrinks as RPM or temperatures change digit counts.
@MainActor
enum MenuBarRenderer {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
    private static let sepFont = NSFont.systemFont(ofSize: 11.0, weight: .regular)

    static func render(
        showRPM: Bool,
        currentRPM: Double?,
        pinnedSensorIds: [String],
        sensorMap: [String: SensorReading]
    ) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: sepFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.65)
        ]

        // Fixed slot widths measured from worst-case strings so width depends ONLY on which fields are enabled.
        let rpmSlotWidth = ceil(("9999" as NSString).size(withAttributes: attrs).width)
        let tempSlotWidth = ceil(("100°" as NSString).size(withAttributes: attrs).width)
        let sepString = "·" as NSString
        let sepWidth = ceil(sepString.size(withAttributes: sepAttrs).width)
        let sepPad: CGFloat = 5.0
        let iconSize: CGFloat = 14.5
        let iconGap: CGFloat = 4.5
        let labelGap: CGFloat = 3.0
        let height: CGFloat = 22.0

        var segments: [(prefix: String?, prefixWidth: CGFloat, value: String, valueWidth: CGFloat)] = []

        if showRPM {
            let valText = currentRPM.map { "\(Int($0.rounded()))" } ?? "----"
            segments.append((nil, 0, valText, rpmSlotWidth))
        }

        for sid in pinnedSensorIds {
            let sensor = sensorMap[sid]
            let short = sensor?.shortName ?? VirtualSensorID.fallbackShortName(for: sid)
            let pWidth = ceil((short as NSString).size(withAttributes: attrs).width)
            let valText = sensor.map { "\(Int($0.celsius.rounded()))°" } ?? "--°"
            segments.append((short, pWidth, valText, tempSlotWidth))
        }

        // Compute exact fixed width for this configuration.
        var totalWidth: CGFloat = iconSize
        if !segments.isEmpty {
            totalWidth += iconGap
            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    totalWidth += sepPad + sepWidth + sepPad
                }
                if seg.prefix != nil {
                    totalWidth += seg.prefixWidth + labelGap
                }
                totalWidth += seg.valueWidth
            }
        }
        totalWidth = ceil(totalWidth) + 2.0

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { bounds in
            var x: CGFloat = 1.0

            // Draw crisp SF Symbol fan icon
            let symConfig = NSImage.SymbolConfiguration(pointSize: 13.0, weight: .medium)
            if let fanSymbol = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: "Fanboy")?
                .withSymbolConfiguration(symConfig) {
                let symSize = fanSymbol.size
                let y = round((bounds.height - symSize.height) / 2.0)
                let drawRect = NSRect(x: x + (iconSize - symSize.width) / 2.0, y: y, width: symSize.width, height: symSize.height)
                fanSymbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            x += iconSize

            guard !segments.isEmpty else { return true }
            x += iconGap

            let textHeight = ceil(font.ascender - font.descender)
            let textY = floor((bounds.height - textHeight) / 2.0) + 0.5

            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    x += sepPad
                    let sepSize = sepString.size(withAttributes: sepAttrs)
                    let sepY = floor((bounds.height - sepSize.height) / 2.0) + 0.5
                    sepString.draw(at: NSPoint(x: x, y: sepY), withAttributes: sepAttrs)
                    x += sepWidth + sepPad
                }

                if let prefix = seg.prefix {
                    (prefix as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
                    x += seg.prefixWidth + labelGap
                }

                // Right-align the changing number inside its fixed-width slot so labels stay completely stationary!
                let valNS = seg.value as NSString
                let valSize = valNS.size(withAttributes: attrs)
                let valX = x + max(0, seg.valueWidth - valSize.width)
                valNS.draw(at: NSPoint(x: valX, y: textY), withAttributes: attrs)
                x += seg.valueWidth
            }

            return true
        }

        image.isTemplate = true
        return image
    }
}
