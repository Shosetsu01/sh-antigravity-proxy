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

    // Simplify the orbital duck for menu-bar sizes. The right edge is reserved for status.
    private func makeIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 28, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setStrokeColor(gray: 0, alpha: 1)
            c.setFillColor(gray: 0, alpha: 1)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.move(to: CGPoint(x: 1.6, y: 7))
            c.addQuadCurve(to: CGPoint(x: 9, y: 7.5), control: CGPoint(x: 5, y: 9))
            c.addCurve(to: CGPoint(x: 16.8, y: 5.2), control1: CGPoint(x: 6, y: 0),
                       control2: CGPoint(x: 16, y: -1))
            c.addLine(to: CGPoint(x: 19.5, y: 5.3))
            c.addQuadCurve(to: CGPoint(x: 16, y: 8), control: CGPoint(x: 19, y: 7.6))
            c.addCurve(to: CGPoint(x: 1.6, y: 7), control1: CGPoint(x: 19, y: 16),
                       control2: CGPoint(x: 1.4, y: 19))
            c.fillPath()
            c.setBlendMode(.clear)
            c.fillEllipse(in: CGRect(x: 13, y: 3.2, width: 2, height: 2))
            c.setLineWidth(1.5)
            c.move(to: CGPoint(x: 1, y: 14.3))
            c.addQuadCurve(to: CGPoint(x: 17, y: 9), control: CGPoint(x: 8, y: 14.3))
            c.strokePath()
            c.setBlendMode(.normal)
            c.fillEllipse(in: CGRect(x: 3, y: 2.3, width: 2.5, height: 2.5))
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
