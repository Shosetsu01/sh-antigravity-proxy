import SwiftUI

struct RouteDiagnosticsView: View {
    @Bindable var model: LauncherModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DiagnosticsPanel(model: model, data: model.diagnostics)
            Divider()
            VoiceCheck(result: model.diagnostics.result)
            Divider()
            DomainInspector(rules: model.bypassHosts)
            Divider()
            LabeledContent(tr("Через прокси", "Via proxy"), value: String(model.routeStats.proxied))
            LabeledContent(tr("По исключениям", "Bypassed"), value: String(model.routeStats.direct))
            LabeledContent(tr("Отклонено по лимиту", "Over limit"), value: String(model.routeStats.limited))
            Text(tr("Только соединения, которые принял лаунчер за сеанс Antigravity. Прямые запросы других программ здесь не видны. Адреса и содержимое не записываются.", "Only connections accepted by the launcher during this Antigravity session are counted. Direct requests from other apps are not visible. Addresses and content are not recorded."))
                .foregroundStyle(.secondary)
            Divider()
            Text(tr("Проверка HTTPS", "HTTPS check")).fontWeight(.medium)
            TextField(ProxyTransport.healthHost, text: $model.probeDomain)
                .accessibilityLabel(tr("Домен проверки HTTPS", "HTTPS probe domain"))
                .disabled(model.isBusy || model.isInstalling || model.proxyPort != nil || model.reconnectProgress != nil)
            if !ProxyTransport.validProbeHost(model.probeHost) {
                Text(tr("Введи домен без протокола и порта или очисти поле.", "Enter a domain without a scheme or port, or clear this field.")).foregroundStyle(.red)
            }
            Text(tr("Раз в 10 секунд через прокси запрашивается /generate_204. Свой сервер должен отвечать на HEAD кодом 204. Пустое поле возвращает проверку Google.", "The proxy requests /generate_204 every 10 seconds. A custom host must return HTTP 204 for HEAD requests. Clear the field to use Google."))
                .foregroundStyle(.secondary)
            if let result = model.lastProbe {
                Text(tr("Последняя проверка · ", "Last check · ") + result)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
    }
}
