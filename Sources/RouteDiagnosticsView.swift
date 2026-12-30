import SwiftUI

struct RouteDiagnosticsView: View {
    @Bindable var model: LauncherModel
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Диагностика маршрута", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Через прокси", value: String(model.routeStats.proxied))
                LabeledContent("По исключениям", value: String(model.routeStats.direct))
                LabeledContent("Отклонено по лимиту", value: String(model.routeStats.limited))
                Text("Только соединения, которые принял лаунчер за сеанс Antigravity. Прямые запросы других программ здесь не видны. Адреса и содержимое не записываются.")
                    .foregroundStyle(.secondary)
                Divider()
                Text("Проверка HTTPS").fontWeight(.medium)
                TextField(ProxyTransport.healthHost, text: $model.probeDomain)
                    .accessibilityLabel("Домен проверки HTTPS")
                    .disabled(model.isBusy || model.isInstalling || model.proxyPort != nil || model.reconnectProgress != nil)
                if !ProxyTransport.validProbeHost(model.probeHost) {
                    Text("Введи домен без протокола и порта или очисти поле.").foregroundStyle(.red)
                }
                Text("Раз в 10 секунд через прокси запрашивается /generate_204. Свой сервер должен отвечать на HEAD кодом 204. Пустое поле возвращает проверку Google.")
                    .foregroundStyle(.secondary)
                if let result = model.lastProbe {
                    Text("Последняя проверка · " + result)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
        }
    }
}
