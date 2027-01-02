import AppIntents
import SwiftUI
import WidgetKit

@main
struct AckwrapWidgets: WidgetBundle {
    var body: some Widget {
        IPWidget()
        if #available(iOS 18, *) {
            VPNControl()
        }
    }
}

private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }

private func status(_ connected: Bool) -> String {
    if connected { return chinese ? "已连接" : "Connected" }
    return chinese ? "未连接" : "Disconnected"
}

private struct IPEntry: TimelineEntry {
    let date: Date
    let snapshot: VPNWidgetSnapshot
}

private struct IPProvider: TimelineProvider {
    func placeholder(in context: Context) -> IPEntry {
        IPEntry(date: Date(), snapshot: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (IPEntry) -> Void) {
        // Gallery previews must not start network probes.
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<IPEntry>) -> Void) {
        Task {
            let snapshot = await VPNWidgetData.timeline()
            let entry = IPEntry(date: Date(), snapshot: snapshot)
            completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(30 * 60))))
        }
    }
}

private struct IPWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AckwrapIP", provider: IPProvider()) { entry in
            IPView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Ackwrap VPN")
        .description(chinese ? "查看 VPN 状态和公网 IP 地址。" : "See the VPN status and public IP addresses.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct IPView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let snapshot: VPNWidgetSnapshot

    private var compact: Bool { family == .systemSmall }
    private var accent: Color { snapshot.connected ? .green : .orange }

    var body: some View {
        if #available(iOS 17, *) {
            content.containerBackground(for: .widget) { background }
        } else {
            content.background(background)
        }
    }

    private var background: Color {
        scheme == .dark ? Color(white: 0.095) : Color(white: 0.99)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text("Ackwrap").font(.system(size: 14, weight: .bold, design: .rounded))
                Spacer(minLength: 0)
                if !compact { connection }
                if #available(iOS 17, *) {
                    Button(intent: SetVPNIntent(connected: !snapshot.connected)) {
                        Image(systemName: "power")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(accent)
                            .frame(width: 28, height: 28)
                            .background(accent.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(snapshot.connected
                        ? (chinese ? "断开 VPN" : "Disconnect VPN")
                        : (chinese ? "连接 VPN" : "Connect VPN"))
                }
            }
            Spacer(minLength: 2)
            if compact {
                connection
                let overseas = snapshot.overseas != nil
                address(overseas ? snapshot.overseas : snapshot.domestic,
                        location: overseas ? snapshot.overseasLocation : snapshot.domesticLocation)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    column(chinese ? "国内 IP" : "Domestic IP", snapshot.domestic, snapshot.domesticLocation)
                    column(chinese ? "国外 IP" : "Overseas IP", snapshot.overseas, snapshot.overseasLocation)
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: 5) {
                if !compact {
                    if let up = snapshot.uploaded { traffic(up, symbol: "arrow.up") }
                    if let down = snapshot.downloaded { traffic(down, symbol: "arrow.down") }
                    Spacer(minLength: 0)
                }
                if let date = snapshot.updatedAt {
                    Text(date, style: .time)
                        .accessibilityLabel(chinese ? "更新时间" : "Last updated")
                        .accessibilityValue(Text(date, style: .time))
                } else {
                    Text(chinese ? "暂无数据" : "No data")
                }
                if compact { Spacer(minLength: 0) }
                if #available(iOS 17, *) {
                    Button(intent: RefreshIPIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chinese ? "刷新 IP" : "Refresh IP")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, compact ? 12 : 15)
        .padding(.vertical, 8)
    }

    private var connection: some View {
        HStack(spacing: 4) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text(status(snapshot.connected))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
        }
    }

    private func column(_ title: String, _ ip: String?, _ location: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
            address(ip, location: location)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func address(_ ip: String?, location: String?) -> some View {
        let long = (ip?.count ?? 0) > 16
        Text(ip ?? "—")
            .font(.system(size: long ? 13 : 17, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .lineLimit(long ? 3 : 1)
            .minimumScaleFactor(0.65)
            .layoutPriority(1)
        if let location, !location.isEmpty {
            Text(location).font(.system(size: 11)).foregroundColor(.secondary)
        }
    }

    private func traffic(_ bytes: Int64, symbol: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
    }
}

@available(iOS 18, *)
private struct VPNControl: ControlWidget {
    private struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool {
            await VPNWidgetData.isConnected()
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "AckwrapVPNControl", provider: Provider()) { connected in
            ControlWidgetToggle("Ackwrap VPN", isOn: connected, action: SetVPNIntent()) { isOn in
                Label(status(isOn), systemImage: isOn ? "checkmark.shield.fill" : "shield")
            }
        }
        .displayName("Ackwrap VPN")
        .description(chinese ? "连接或断开 Ackwrap VPN。" : "Connect or disconnect Ackwrap VPN.")
    }
}
