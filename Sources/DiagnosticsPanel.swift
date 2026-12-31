import AppKit
import SwiftUI

struct DiagnosticsPanel: View {
    let model: LauncherModel
    @Bindable var data: SessionDiagnostics
    @State private var preview: String?
    @State private var history = false
    @State private var confirmReset = false
    @State private var copyFailed = false

    private var validHost: Bool {
        let host = data.socketHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.isEmpty || DiagnosticProbe.validSocketHost(host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(tr("Время запроса HTTPS", "HTTPS request time"),
                           value: data.latencyMS.map { "\($0) " + tr("мс", "ms") } ?? "—")
            LabeledContent(tr("Восстановлений с запуска", "Recoveries since launch"), value: String(data.recoveries))
            if !data.samples.isEmpty { SpeedGraph(samples: data.samples) }
            Divider()
            TextField(tr("Сервер WebSocket (необязательно)", "WebSocket host (optional)"), text: $data.socketHost)
                .disabled(data.running)
                .onChange(of: data.socketHost) { _, _ in data.result = nil }
            Text(tr("Только домен. Проверяется WSS на пути / через прокси. Оставь пустым, чтобы пропустить.",
                    "Domain only. Tests WSS at / through the proxy. Leave blank to skip."))
                .font(.caption).foregroundStyle(validHost ? Color.secondary : .red)
            HStack {
                Button(tr("Проверить подключение", "Test connection")) { Task { await model.runDiagnostics() } }
                    .disabled(data.running || model.proxyPort == nil || !model.networkAvailable || model.isBusy || !validHost)
                    .accessibilityIdentifier("diagnose-route")
                if data.running { ProgressView().controlSize(.small) }
            }
            if !model.networkAvailable {
                Text(DiagnosticIssue.offline.advice)
            } else if model.proxyPort == nil && data.result == nil {
                Text(tr("Сначала подключи прокси.", "Connect the proxy first.")).foregroundStyle(.secondary)
            }
            if model.networkAvailable, let result = data.result {
                if let issue = result.issue {
                    Text(issue.advice).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Text(tr("Последний успешный этап", "Last successful step") + " · " + (result.lastPassed ?? "—"))
                        .font(.caption)
                }
                ForEach(result.rows, id: \.0) { name, outcome in
                    LabeledContent(name) {
                        Text(outcome.title)
                            .foregroundStyle(outcome == .failed ? Color.red : outcome == .passed ? .green : .secondary)
                    }
                }
            }
            Divider()
            DisclosureGroup(tr("События", "Events") + " · \(data.events.count)", isExpanded: $history) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Последние 100 событий хранятся до выхода.", "Up to 100 events kept until quit."))
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(data.events.reversed()) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            Text(entry.kind.title)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(tr("Предпросмотр отчёта…", "Preview report…")) {
                copyFailed = false
                preview = data.report
            }
            .accessibilityIdentifier("preview-report")
            Button(role: .destructive) { confirmReset = true } label: {
                Label(tr("Сбросить диагностику…", "Reset diagnostics…"), systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("reset-diagnostics")
            .alert(tr("Сбросить диагностику?", "Reset diagnostics?"), isPresented: $confirmReset) {
                Button(tr("Сбросить", "Reset"), role: .destructive) {
                    model.clearDiagnostics()
                    history = false
                }
                Button(tr("Отмена", "Cancel"), role: .cancel) {}
            } message: {
                Text(tr("Журнал, график, счётчики маршрутов и восстановлений, результаты и адрес WebSocket будут очищены. Соединение и общий трафик сохранятся.",
                        "Clears events, graph, route and recovery counts, results and the WebSocket host. The connection and traffic totals stay intact."))
            }
        }
        .font(.callout)
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("Отчёт о соединении", "Connection report")).font(.headline)
                ScrollView {
                    Text(preview ?? "").font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                if copyFailed { Text(tr("Не удалось скопировать.", "Copy failed.")).foregroundStyle(.red) }
                HStack {
                    Button(tr("Закрыть", "Close")) { preview = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(tr("Скопировать", "Copy")) {
                        guard let preview else { return }
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(preview, forType: .string) { self.preview = nil }
                        else { copyFailed = true }
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(16).frame(width: 336, height: 340)
        }
    }
}

private struct SpeedGraph: View {
    let samples: [RateSample]

    private func speed(_ value: Double) -> String {
        let megabytes = value >= 1_000_000
        let formatted = (value / (megabytes ? 1_000_000 : 1000)).formatted(.number.precision(.fractionLength(0...2)))
        return formatted + " " + (megabytes ? tr("МБ/с", "MB/s") : tr("КБ/с", "KB/s"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(speed(samples.last?.up ?? 0), systemImage: "arrow.up").foregroundStyle(.blue)
                Spacer()
                Label(speed(samples.last?.down ?? 0), systemImage: "arrow.down").foregroundStyle(.teal)
            }.monospacedDigit()
            Canvas { context, size in
                let peak = max(1, samples.map { max($0.up, $0.down) }.max() ?? 1)
                for sending in [true, false] {
                    var path = Path()
                    for (i, sample) in samples.enumerated() {
                        let value = sending ? sample.up : sample.down
                        let x = size.width * Double(60 - samples.count + i) / 59
                        let point = CGPoint(x: x, y: 2 + (size.height - 4) * (1 - value / peak))
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(sending ? .blue : .teal),
                                   style: StrokeStyle(lineWidth: 1.8, dash: sending ? [4, 2] : []))
                }
            }
            .frame(height: 60)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            Text(tr("Последние 60 замеров · пунктир — отправка", "Last 60 samples · dashed line is upload"))
                .font(.caption).foregroundStyle(.secondary)
        }.accessibilityIdentifier("traffic-history")
    }
}
