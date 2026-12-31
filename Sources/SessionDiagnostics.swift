import Foundation
import Observation

enum DiagnosticEvent {
    case connected, fallback, lost, restored, disconnected, failed, networkDown, networkUp, primary, checked, retry, cancelled

    var title: String {
        switch self {
        case .connected: tr("Подключено", "Connected")
        case .fallback: tr("Выбран резерв", "Using fallback")
        case .lost: tr("Связь потеряна", "Connection lost")
        case .restored: tr("Связь восстановлена", "Connection restored")
        case .disconnected: tr("Прокси отключён", "Proxy disconnected")
        case .failed: tr("Не удалось подключиться", "Connection failed")
        case .networkDown: tr("Сеть недоступна", "Network unavailable")
        case .networkUp: tr("Сеть доступна", "Network available")
        case .primary: tr("Возврат на основной канал", "Back on primary")
        case .checked: tr("Диагностика завершена", "Diagnostics finished")
        case .retry: tr("Повторная попытка", "Retrying connection")
        case .cancelled: tr("Повторы остановлены", "Retries stopped")
        }
    }
}

struct RateSample {
    let up: Double
    let down: Double
}

@MainActor @Observable
final class SessionDiagnostics {
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let kind: DiagnosticEvent
    }
    private(set) var events: [Entry] = []
    private(set) var samples: [RateSample] = []
    private(set) var recoveries = 0
    var latencyMS: Int?
    var result: DiagnosticResult?
    var running = false
    var socketHost = ""

    // Only closed enums and numeric measurements can reach the clipboard.
    var report: String {
        var lines = ["SH Antigravity Proxy", tr("Восстановлений", "Recoveries") + " · \(recoveries)"]
        if let latencyMS { lines.append("HTTPS · \(latencyMS) ms") }
        if let result {
            lines += result.rows.map { $0.0 + " · " + $0.1.title }
            if let issue = result.issue { lines.append(issue.advice) }
        }
        if !events.isEmpty {
            lines.append(tr("События", "Events"))
            lines += events.map { $0.date.formatted(date: .omitted, time: .standard) + "  " + $0.kind.title }
        }
        return lines.joined(separator: "\n")
    }

    func resetRoute() {
        result = nil
        latencyMS = nil
        samples.removeAll()
        baseline = nil
    }
    @ObservationIgnored private var baseline: (ContinuousClock.Instant, UInt64, UInt64)?

    func record(_ kind: DiagnosticEvent) {
        if events.count == 100 { events.removeFirst() }
        events.append(Entry(kind: kind))
    }

    func clear() {
        events.removeAll()
        recoveries = 0
        socketHost = ""
        resetRoute()
    }

    func begin(_ totals: ConnectionStatistics, restored: Bool) {
        result = nil
        samples.removeAll()
        baseline = (totals.startedAt, totals.sentBytes, totals.receivedBytes)
        if restored { recoveries += 1 }
        record(restored ? .restored : .connected)
    }

    func sample(_ totals: ConnectionStatistics, now: ContinuousClock.Instant = .now) {
        guard totals.isActive else { return }
        guard let (time, sent, received) = baseline else {
            baseline = (now, totals.sentBytes, totals.receivedBytes)
            return
        }
        let duration = time.duration(to: now)
        guard duration >= .milliseconds(500) else { return }
        baseline = (now, totals.sentBytes, totals.receivedBytes)
        guard totals.sentBytes >= sent, totals.receivedBytes >= received else { return }
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        if samples.count == 60 { samples.removeFirst() }
        samples.append(RateSample(up: Double(totals.sentBytes - sent) / seconds,
                                  down: Double(totals.receivedBytes - received) / seconds))
    }
}
