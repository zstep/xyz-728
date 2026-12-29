import SwiftUI
import WidgetKit

/// The extension bundles the generic Pengbao status widget and, on iOS 16.2+, the live activity.
@main
enum DSHWidgets {
  @MainActor
  static func main() {
    if #available(iOS 16.2, *) {
      DSHWidgetsWithLiveActivity.main()
    } else {
      DSHHomeWidgets.main()
    }
  }
}

private struct StatusEntry: TimelineEntry {
  let date: Date
}

private struct StatusProvider: TimelineProvider {
  func placeholder(in context: Context) -> StatusEntry { StatusEntry(date: Date()) }
  func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
    completion(StatusEntry(date: Date()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
    let now = Date()
    completion(Timeline(entries: [StatusEntry(date: now)], policy: .after(now.addingTimeInterval(1800))))
  }
}

private struct StatusView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("鹏宝 AI").font(.headline)
      Text("打开应用继续对话").font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .padding(12)
  }
}

struct DSHStatusWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PengbaoStatus", provider: StatusProvider()) { _ in
      StatusView()
    }
    .configurationDisplayName("鹏宝 AI")
    .description("查看鹏宝 AI 状态。")
    .supportedFamilies([.systemSmall])
  }
}

struct DSHHomeWidgets: WidgetBundle {
  var body: some Widget {
    DSHStatusWidget()
  }
}

@available(iOS 16.2, *)
struct DSHWidgetsWithLiveActivity: WidgetBundle {
  var body: some Widget {
    DSHStatusWidget()
    DSHLiveActivityWidget()
  }
}
