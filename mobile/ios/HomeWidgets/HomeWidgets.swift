import SwiftUI
import WidgetKit

private struct Summary: TimelineEntry {
    let date: Date
    let value: String
    var expires: Date? = nil
}

private struct Source: TimelineProvider {
    let days: Bool
    func placeholder(in context: Context) -> Summary { Summary(date: Date(), value: "打开更新") }
    func getSnapshot(in context: Context, completion: @escaping (Summary) -> Void) {
        completion(placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Summary>) -> Void) {
        completion(Timeline(entries: entries(), policy: .never))
    }
    func entries() -> [Summary] {
        let now = Date()
        let store = UserDefaults(suiteName: "group.io.github.zuohang1412.yangyang")
        // WidgetKit owns the resulting timeline. Do not reuse a delivery
        // when a removed widget is later added again.
        let key = days ? "days" : "today"
        guard let data = store?.dictionary(forKey: key),
              let ms = data["expires"] as? NSNumber else {
            return [Summary(date: now, value: "打开更新")]
        }
        store?.removeObject(forKey: key)
        let expiry = Date(timeIntervalSince1970: ms.doubleValue / 1000)
        let stale = Summary(date: max(now, expiry), value: "已过期 · 打开更新")
        guard expiry > now else { return [stale] }
        let n = data[days ? "days" : "today"] as? Int
        let text = n.map { String($0) + (days ? " 天" : " 项") } ?? "暂无纪念日"
        return [Summary(date: now, value: text, expires: expiry), stale]
    }
}

private struct Metric: Widget {
    init() { days = false }
    init(days: Bool) { self.days = days }
    let days: Bool
    var body: some WidgetConfiguration {
        let kind = days ? "days" : "today"
        let title = days ? "纪念日倒数" : "今日待办"
        return StaticConfiguration(kind: kind, provider: Source(days: days)) { item in
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: days ? "calendar" : "checkmark.circle").font(.subheadline)
                Text(item.value).font(.title2.bold()).minimumScaleFactor(0.65).privacySensitive()
                if let end = item.expires {
                    Text("有效至 " + end.formatted(date: .omitted, time: .shortened))
                        .font(.caption).minimumScaleFactor(0.75)
                } else {
                    Text("秧秧").font(.caption)
                }
            }
            .widgetURL(URL(string: "yangyang-home://" + kind))
            .summaryBackground()
        }
        .configurationDisplayName(title)
        .description("隐藏标题和姓名，打开秧秧更新。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private extension View {
    @ViewBuilder func summaryBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { Color.green.opacity(0.13) }
        } else {
            padding()
        }
    }
}

@main
struct HomeWidgets: WidgetBundle {
    var body: some Widget {
        Metric(days: false)
        Metric(days: true)
    }
}
