// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct MelodyEntry: TimelineEntry { let date: Date }
struct MelodyProvider: TimelineProvider {
  func placeholder(in context: Context) -> MelodyEntry { MelodyEntry(date: .now) }
  func getSnapshot(in context: Context, completion: @escaping (MelodyEntry) -> Void) {
    completion(MelodyEntry(date: .now))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<MelodyEntry>) -> Void) {
    completion(Timeline(entries: [MelodyEntry(date: .now)], policy: .never))
  }
}

struct MelodyComplicationView: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    Group {
      switch family {
      case .accessoryRectangular:
        Label {
          VStack(alignment: .leading) {
            Text("Melody").font(.headline)
            Text("Playback controls").font(.caption)
          }
        } icon: { melodyIcon.frame(width: 32, height: 32) }
      case .accessoryInline: Label("Melody", image: "MelodyComplicationIcon")
      default: melodyIcon.padding(3)
      }
    }.containerBackground(.clear, for: .widget)
      .widgetURL(URL(string: "melodywatch://player")).accessibilityLabel("Open Melody playback controls")
  }
  private var melodyIcon: some View {
    Image("MelodyComplicationIcon").renderingMode(.original).resizable().scaledToFit().clipShape(Circle())
  }
}

@main struct MelodyComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "MelodyWatchControls", provider: MelodyProvider()) { _ in MelodyComplicationView() }
      .configurationDisplayName("Melody controls")
      .description("Open play, pause, next and Crown volume controls.")
      .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
  }
}
