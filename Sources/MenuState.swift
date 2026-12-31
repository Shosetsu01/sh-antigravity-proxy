import AppKit

enum MenuState: CaseIterable, Sendable {
    case idle, connecting, connected, offline, failed

    var title: String {
        switch self {
        case .idle: tr("Не подключён", "Disconnected")
        case .connecting: tr("Подключение", "Connecting")
        case .connected: tr("Подключён", "Connected")
        case .offline: tr("Жду сеть", "Waiting for network")
        case .failed: tr("Ошибка подключения", "Connection failed")
        }
    }

    @MainActor private static let icons = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.makeIcon()) })
    @MainActor var icon: NSImage { Self.icons[self] ?? makeIcon() }

    // Keep the duck and arch distinct at menu-bar size. The right edge is reserved for status.
    private func makeIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 28, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setStrokeColor(gray: 0, alpha: 1)
            c.setFillColor(gray: 0, alpha: 1)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.setLineWidth(2.1)
            c.move(to: CGPoint(x: 1.25, y: 15))
            c.addCurve(to: CGPoint(x: 18.5, y: 8), control1: CGPoint(x: 3, y: 2),
                       control2: CGPoint(x: 13, y: -2))
            c.strokePath()
            c.move(to: CGPoint(x: 4.5, y: 11))
            c.addQuadCurve(to: CGPoint(x: 10, y: 12), control: CGPoint(x: 7, y: 13))
            c.addCurve(to: CGPoint(x: 16.4, y: 10), control1: CGPoint(x: 7.8, y: 6),
                       control2: CGPoint(x: 15, y: 5))
            c.addLine(to: CGPoint(x: 19, y: 11))
            c.addLine(to: CGPoint(x: 16, y: 12.5))
            c.addCurve(to: CGPoint(x: 4.5, y: 11), control1: CGPoint(x: 16, y: 18.5),
                       control2: CGPoint(x: 4, y: 18.5))
            c.fillPath()
            c.clear(CGRect(x: 13, y: 8.6, width: 1.6, height: 1.6))
            c.setLineWidth(1.7)
            switch self {
            case .idle:
                c.strokeEllipse(in: CGRect(x: 21.5, y: 10, width: 5, height: 5))
            case .connected:
                c.addLines(between: [CGPoint(x: 20.5, y: 12), CGPoint(x: 23, y: 14.5), CGPoint(x: 27, y: 9)])
                c.strokePath()
            case .connecting:
                for x in [20, 23, 26] { c.fillEllipse(in: CGRect(x: x, y: 12, width: 2, height: 2)) }
            case .offline:
                c.addLines(between: [CGPoint(x: 21, y: 15), CGPoint(x: 26, y: 8)])
                c.strokePath()
            case .failed:
                c.addLines(between: [CGPoint(x: 24, y: 7), CGPoint(x: 24, y: 11)])
                c.strokePath()
                c.fillEllipse(in: CGRect(x: 23, y: 13, width: 2, height: 2))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
