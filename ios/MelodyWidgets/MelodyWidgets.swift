// SPDX-License-Identifier: GPL-3.0-only
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct MelodyWidgets: WidgetBundle {
  var body: some Widget {
    playbackActivity()
    #if !NO_APP_GROUP
    MelodyPlaybackWidget()
    #endif
  }
  // WidgetBundleBuilder supports availability-only optional widgets, not an
  // if/else. Its public availability wrapper keeps one ActivityConfiguration
  // for these attributes on each OS, while preserving iOS 17 support.
  private func playbackActivity() -> some Widget {
    if #available(iOS 18.0, *) {
      return WidgetBundleBuilder.buildOptional(WidgetBundleBuilder.buildLimitedAvailability(MelodyLiveActivity()))
    } else {
      return WidgetBundleBuilder.buildOptional(WidgetBundleBuilder.buildLimitedAvailability(LegacyMelodyLiveActivity()))
    }
  }
}

struct PlaybackArtwork: View {
  var name: String?
  var data: Data? = nil
  var body: some View {
    Group {
      if let name, let folder = WidgetFiles.folder,
        let image = UIImage(contentsOfFile: folder.appendingPathComponent(name).path) {
        Image(uiImage: image).resizable().scaledToFill()
      } else if let data, let image = UIImage(data: data) {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "opticaldisc").resizable().scaledToFit().padding(10)
          .foregroundStyle(.secondary).background(.quaternary)
      }
    }.clipShape(RoundedRectangle(cornerRadius: 10))
  }
}

struct PlaybackButtons: View {
  var state: PlaybackCard.ContentState
  var large = false
  var watch = false
  var body: some View {
    HStack(spacing: watch ? 8 : large ? 24 : 20) {
      if !watch {
        Button(intent: PlaybackButtonIntent(.previous, engine: state.engine, entry: state.entry)) {
          Label("Previous", systemImage: "backward.end.fill")
            .frame(width: large ? 64 : 36, height: large ? 56 : 36)
        }
      }
      Button(intent: PlaybackButtonIntent(state.playing ? .pause : .play, engine: state.engine, entry: state.entry)) {
        Label(state.playing ? "Pause" : "Play", systemImage: state.playing ? "pause.fill" : "play.fill")
          .font(.system(size: watch ? 30 : large ? 40 : 22, weight: .semibold))
          .frame(width: watch ? 44 : large ? 72 : 40, height: watch ? 44 : large ? 56 : 36)
      }
      Button(intent: PlaybackButtonIntent(.next, engine: state.engine, entry: state.entry)) {
        Label("Next", systemImage: "forward.end.fill")
          .frame(width: watch ? 44 : large ? 64 : 36, height: watch ? 44 : large ? 56 : 36)
      }
    }.labelStyle(.iconOnly).buttonStyle(.plain)
      .font(.system(size: watch ? 26 : large ? 29 : 19, weight: .semibold))
      .disabled(state.entry.isEmpty)
  }
}

struct LockScreenPlaybackCard: View {
  var state: PlaybackCard.ContentState
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 14) {
        PlaybackArtwork(name: state.artwork, data: state.artworkData).frame(width: 72, height: 72)
        VStack(alignment: .leading, spacing: 6) {
          Text(state.title).font(.headline).lineLimit(2)
          Text(state.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      PlaybackButtons(state: state, large: true).frame(maxWidth: .infinity, alignment: .center)
    }.padding(12).widgetURL(URL(string: "melody://player"))
  }
}

struct PlaybackCardView: View {
  var state: PlaybackCard.ContentState
  var body: some View {
    HStack(spacing: 14) {
      PlaybackArtwork(name: state.artwork).frame(width: 64, height: 64)
      VStack(alignment: .leading, spacing: 7) {
        Text(state.title).font(.headline).lineLimit(1)
        Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        PlaybackButtons(state: state)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.widgetURL(URL(string: "melody://player"))
  }
}

@available(iOS 18.0, *)
struct MelodyLiveActivity: Widget {
  var body: some WidgetConfiguration {
    LegacyMelodyLiveActivity().body.supplementalActivityFamilies([.small])
  }
}

struct LegacyMelodyLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: PlaybackCard.self) { context in
      Group {
        if #available(iOS 18.0, *) { AdaptivePlaybackActivity(state: context.state) }
        else {
          LockScreenPlaybackCard(state: context.state)
            .activityBackgroundTint(Color(UIColor.secondarySystemBackground))
        }
      }
        .activitySystemActionForegroundColor(.blue)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          PlaybackArtwork(name: context.state.artwork, data: context.state.artworkData).frame(width: 48, height: 48)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(context.state.title).font(.headline).lineLimit(2)
        }
        DynamicIslandExpandedRegion(.bottom) {
          PlaybackButtons(state: context.state, large: true).frame(maxWidth: .infinity).padding(8)
        }
      } compactLeading: {
        Image(systemName: "music.note")
      } compactTrailing: {
        Image(systemName: context.state.playing ? "waveform" : "pause.fill")
      } minimal: {
        Image(systemName: "music.note")
      }.widgetURL(URL(string: "melody://player"))
    }
  }
}

@available(iOS 18.0, *)
struct AdaptivePlaybackActivity: View {
  @Environment(\.activityFamily) private var family
  var state: PlaybackCard.ContentState
  var body: some View {
    Group {
      if family == .small {
        HStack(spacing: 8) {
          PlaybackArtwork(name: nil, data: state.artworkData).frame(width: 60, height: 60)
          VStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
              Text(state.title).font(.caption.weight(.semibold)).lineLimit(1)
              Text(state.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            PlaybackButtons(state: state, watch: true)
          }
        }.padding(6)
          .environment(\.colorScheme, .dark)
          .foregroundStyle(.white)
      } else { LockScreenPlaybackCard(state: state) }
    }
    .activityBackgroundTint(family == .small ? .black : Color(UIColor.secondarySystemBackground))
  }
}

struct PlaybackEntry: TimelineEntry {
  var date: Date
  var state: PlaybackCard.ContentState
}
struct PlaybackProvider: TimelineProvider {
  func placeholder(in context: Context) -> PlaybackEntry { PlaybackEntry(date: .now, state: .empty) }
  func getSnapshot(in context: Context, completion: @escaping (PlaybackEntry) -> Void) {
    completion(PlaybackEntry(date: .now, state: WidgetFiles.read()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<PlaybackEntry>) -> Void) {
    completion(Timeline(entries: [PlaybackEntry(date: .now, state: WidgetFiles.read())], policy: .never))
  }
}
struct MelodyPlaybackWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetFiles.kind, provider: PlaybackProvider()) { entry in
      VStack(alignment: .leading, spacing: 10) {
        PlaybackCardView(state: entry.state)
        if !entry.state.entry.isEmpty {
          HStack(spacing: 4) {
            Text("Updated")
            Text(entry.state.updated, style: .relative)
          }.font(.caption2).foregroundStyle(.secondary)
        }
      }.containerBackground(Color(UIColor.secondarySystemBackground), for: .widget)
    }.configurationDisplayName("Melody playback")
      .description("Album art and playback controls for your current music.")
      .supportedFamilies([.systemMedium])
  }
}
