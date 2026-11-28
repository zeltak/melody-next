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
  @Environment(\.widgetRenderingMode) private var rendering
  var body: some View {
    Group {
      switch family {
      case .accessoryRectangular:
        Label {
          VStack(alignment: .leading) {
            Text("Melody").font(.headline).widgetAccentable()
            Text("Playback controls").font(.caption)
          }
        } icon: { melodyIcon.frame(width: 32, height: 32) }
      case .accessoryInline: Label("Melody", image: "MelodyBirdMono")
      default:
        ZStack {
          AccessoryWidgetBackground()
          melodyIcon.padding(5)
        }
      }
    }.containerBackground(.clear, for: .widget)
      .widgetURL(URL(string: "melodywatch://player")).accessibilityLabel("Open Melody playback controls")
  }
  /// The Melody bird: in colour, with its cream edge so its dark body reads
  /// on a dark face as on a light one; on a tinted or vibrant face, one
  /// colour with its eye and record cut out, tinted as the face is -- a full
  /// picture there came out a black square.
  @ViewBuilder private var melodyIcon: some View {
    if rendering == .fullColor {
      Image("MelodyBird").resizable().scaledToFit()
    } else {
      Image("MelodyBirdMono").resizable().renderingMode(.template).scaledToFit().widgetAccentable()
    }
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
