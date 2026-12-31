import AppKit
import SwiftUI

struct ConnectionStatusCard: View {
    let model: LauncherModel
    var menuProfile: String?
    private var compact: Bool { menuProfile != nil }
    private static let artwork = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: Self.artwork)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: compact ? 40 : 48, height: compact ? 40 : 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    if let menuProfile {
                        HStack(spacing: 6) {
                            Text(verbatim: menuProfile)
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                                .help(menuProfile)
                                .accessibilityLabel(Text(verbatim: tr("Профиль", "Profile") + " · " + menuProfile))
                                .accessibilityIdentifier("menu-profile")
                            Spacer(minLength: 0)
                            badge
                        }
                        routeTitle
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { routeTitle; Spacer(minLength: 4); badge }
                            VStack(alignment: .leading, spacing: 4) { routeTitle; badge }
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("Antigravity").foregroundStyle(.secondary)
                        Text(editorStatus)
                            .foregroundStyle(model.clientPaused ? Color.orange : .primary)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            if model.waitingForNetwork || model.startupPending {
                Text(tr("Подключение продолжится, когда появится сеть.", "Connection will resume when the network returns."))
                    .font(.callout).padding([.horizontal, .bottom], 12)
            } else if let phase = model.connectionPhase {
                Text(phase)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("connection-phase")
            }
            if let error = model.connectionError {
                Label(compact ? tr("Подробности ошибки в окне лаунчера.", "Open the launcher for error details.") : error, systemImage: "exclamationmark.triangle.fill")
                    .lineLimit(compact ? 2 : nil)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("connection-error")
            }

            if model.usingFallback {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    if let title = model.activeReserveTitle, !compact {
                        Text(tr("Резервный профиль", "Backup profile") + " · " + title).fontWeight(.medium)
                    }
                    if model.primarySuccesses == 1 && !model.primaryFailed {
                        Text(tr("Первая проверка прошла. Нужна ещё одна.", "First check passed. One more required."))
                    }
                    if model.testingPrimary {
                        Label(tr("Проверяю основной канал…", "Checking primary route…"), systemImage: "hourglass")
                    } else if model.primaryReady {
                        Text(tr("Основной канал доступен. Текущие соединения откроются заново.", "Primary route available. Active connections will reopen."))
                        Button(tr("Вернуться на основной канал", "Switch back to primary")) {
                            Task { await model.checkPrimary(switchNow: true) }
                        }.disabled(!model.canCheckPrimary)
                    } else {
                        Text(model.primaryFailed ? tr("Проверка не прошла. Резерв продолжает работать.", "Check failed. Still using fallback.") : tr("Работает резерв", "Using fallback"))
                        Button(tr("Проверить основной канал", "Check primary route")) {
                            Task { await model.checkPrimary() }
                        }.disabled(!model.canCheckPrimary)
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
            }
            if let statistics = model.connectionStatistics {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if !statistics.isActive {
                        Text(tr("Последнее подключение", "Last connection"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if statistics.isActive {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in metrics(statistics) }
                    } else {
                        metrics(statistics)
                    }
                }
                .padding(12)
            }
        }
        .modifier(LauncherSurface(featured: true))
    }

    private var routeTitle: some View {
        let mode = model.reconnectProgress?.mode ?? model.activeMode ?? model.mode
        let title: String = switch mode {
        case .password, .key: tr("SSH-прокси", "SSH proxy")
        case .local, .shadowsocks, .hysteria: mode.title
        }
        return Text(compact ? model.menuRoute : title)
            .font(compact ? .callout.weight(.medium) : .title3.weight(.semibold))
            .fixedSize(horizontal: !compact, vertical: true)
            .accessibilityIdentifier("connection-route")
    }

    private var badge: some View {
        let state: (text: String, icon: String?, color: Color)
        if model.waitingForNetwork || model.startupPending {
            state = (tr("Жду сеть", "Waiting for network"), "wifi.slash", .orange)
        } else if let progress = model.reconnectProgress {
            state = (tr("Попытка \(progress.attempt) из \(progress.limit)", "Attempt \(progress.attempt) of \(progress.limit)"), nil, .orange)
        } else if model.connectionPhase != nil {
            state = (tr("Подключение…", "Connecting…"), nil, .accentColor)
        } else if model.interruption != nil {
            state = (tr("Связь потеряна", "Connection lost"), "exclamationmark.triangle.fill", .orange)
        } else if model.proxyPort != nil && model.connectionStatistics?.isActive == true {
            state = (tr("Подключён", "Connected"), "checkmark.circle.fill", .green)
        } else {
            state = (tr("Не подключён", "Disconnected"), "circle", .secondary)
        }
        return HStack(spacing: 4) {
            if let icon = state.icon {
                Image(systemName: icon).foregroundStyle(state.color).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            Text(state.text).accessibilityIdentifier("connection-status")
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(state.color.opacity(0.12), in: Capsule())
        .fixedSize()
    }

    private var editorStatus: String {
        if model.clientPaused { return tr("на паузе", "paused") }
        if model.appRunning { return model.launchedHere ? tr("запущен из лаунчера", "started by launcher") : tr("запущен отдельно", "running separately") }
        return model.appInstalled ? tr("готов к запуску", "ready to launch") : tr("не установлен", "not installed")
    }

    private func metrics(_ statistics: ConnectionStatistics) -> some View {
        TrafficMetrics(sentBytes: statistics.sentBytes, receivedBytes: statistics.receivedBytes,
                       elapsed: statistics.elapsed(at: .now), connections: statistics.usesSSH ? model.confirmedSSHConnections : nil)
    }
}

struct TrafficMetrics: View {
    let sentBytes: UInt64
    let receivedBytes: UInt64
    let elapsed: Duration
    let connections: Int?
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { sent; received; time; connectionCount }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow { sent; received }
                GridRow { time; connectionCount }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func megabytes(_ bytes: UInt64) -> String {
        let format = FloatingPointFormatStyle<Double>.number.locale(locale).precision(.fractionLength(0...2))
        if bytes > 0 && bytes < 10_000 { return "<" + 0.01.formatted(format) }
        return (Double(bytes) / 1_000_000).formatted(format)
    }

    private var sent: some View {
        metric(tr("Отправлено", "Sent"), icon: "arrow.up", color: .blue, value: megabytes(sentBytes), unit: tr("МБ", "MB"), id: "traffic-sent")
            .help(tr("Через прокси отправлено \(sentBytes.formatted(.number.locale(locale))) байт. 1 МБ = 1 000 000 байт.", "\(sentBytes.formatted(.number.locale(locale))) bytes sent through the proxy. 1 MB = 1,000,000 bytes."))
    }

    private var received: some View {
        metric(tr("Получено", "Received"), icon: "arrow.down", color: .teal, value: megabytes(receivedBytes), unit: tr("МБ", "MB"), id: "traffic-received")
            .help(tr("Через прокси получено \(receivedBytes.formatted(.number.locale(locale))) байт. Прямые адреса и проверки связи исключены.", "\(receivedBytes.formatted(.number.locale(locale))) bytes received through the proxy. Excludes direct connections and health checks."))
    }

    private var time: some View {
        metric(tr("Время", "Duration"), icon: "clock", color: .secondary,
               value: elapsed.formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2))), id: "traffic-elapsed")
            .help(tr("Время с последнего успешного подключения.", "Time since the last successful connection."))
    }

    @ViewBuilder private var connectionCount: some View {
        if let connections {
            metric(tr("Соединения", "Connections"), icon: "link", color: .secondary, value: connections.formatted(.number.locale(locale)), id: "traffic-connections")
                .help(tr("Соединения, подтверждённые SSH-сервером. Проверки связи исключены.", "Connections confirmed by the SSH server, excluding health checks."))
        }
    }

    private func metric(_ title: String, icon: String, color: Color, value: String, unit: String? = nil, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                Text(title).foregroundStyle(.primary.opacity(0.75))
            }
            .font(.caption.weight(.medium))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                if let unit { Text(unit).font(.caption).foregroundStyle(.primary.opacity(0.75)) }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .frame(minWidth: 78, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}
