import SwiftUI

extension Color {
    static let codexAccent = Color(red: 0x40 / 255, green: 0x9C / 255, blue: 0xFF / 255)
    static let claudeAccent = Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255)
    static let quotaWarn = Color(red: 1, green: 0x9F / 255, blue: 0x0A / 255)
    static let quotaDanger = Color(red: 1, green: 0x45 / 255, blue: 0x3A / 255)
}

func quotaColor(_ remaining: Double, accent: Color) -> Color {
    if remaining < 10 { return .quotaDanger }
    if remaining < 30 { return .quotaWarn }
    return accent
}

func resetText(_ date: Date?, now: Date = Date()) -> String {
    guard let date else { return "" }
    let s = date.timeIntervalSince(now)
    if s <= 60 { return "即将重置" }
    let m = Int(s / 60)
    if m < 60 { return "\(m) 分钟后" }
    let h = m / 60
    if h < 24 { return m % 60 == 0 ? "\(h) 小时后" : "\(h) 时 \(m % 60) 分后" }
    let d = h / 24
    return h % 24 == 0 ? "\(d) 天后" : "\(d) 天 \(h % 24) 时后"
}

struct QuotaRing: View {
    let window: QuotaWindow
    let accent: Color
    var size: CGFloat = 46

    var body: some View {
        let color = quotaColor(window.remaining, accent: accent)
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(0.001, window.remaining / 100))
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.45), radius: 3)
                Text("\(Int(window.remaining.rounded()))")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            .frame(width: size, height: size)
            Text(window.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .help(window.resetsAt == nil ? "剩余 \(Int(window.remaining.rounded()))%" : "剩余 \(Int(window.remaining.rounded()))%，\(resetText(window.resetsAt))重置")
    }
}

struct ProviderRow: View {
    let status: ProviderStatus

    var accent: Color { status.id == "codex" ? .codexAccent : .claudeAccent }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(accent).frame(width: 7, height: 7)
                    Text(status.name).font(.system(size: 13, weight: .semibold))
                }
                if let plan = status.plan {
                    Text(plan).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if let first = status.windows.first(where: { $0.resetsAt != nil }) {
                    Text("\(first.label) · \(resetText(first.resetsAt))重置")
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            .frame(minWidth: 96, alignment: .leading)
            Spacer(minLength: 0)
            if let error = status.error, status.windows.isEmpty {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(width: 160, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    ForEach(status.windows.prefix(2)) { QuotaRing(window: $0, accent: accent) }
                }
            }
        }
    }
}

struct PanelView: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.providers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取额度…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(width: 220, height: 40)
            }
            ForEach(Array(store.providers.enumerated()), id: \.element.id) { index, status in
                if index > 0 { Divider().opacity(0.4) }
                ProviderRow(status: status)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}
