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
  var controls: WidgetControls = .empty
  /// The medium widget shows its list of outputs instead of the player.
  var picking = false
}
struct PlaybackProvider: TimelineProvider {
  func placeholder(in context: Context) -> PlaybackEntry { PlaybackEntry(date: .now, state: .empty) }
  func getSnapshot(in context: Context, completion: @escaping (PlaybackEntry) -> Void) {
    completion(entry())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<PlaybackEntry>) -> Void) {
    var entries = [entry()]
    // An open list of outputs closes by itself after a minute.
    if let opened = WidgetPicker.opened {
      var closed = entries[0]
      closed.date = opened.addingTimeInterval(WidgetPicker.lasts)
      closed.picking = false
      entries.append(closed)
    }
    completion(Timeline(entries: entries, policy: .never))
  }
  private func entry() -> PlaybackEntry {
    PlaybackEntry(date: .now, state: WidgetFiles.read(), controls: WidgetFiles.readControls(),
      picking: WidgetPicker.opened != nil)
  }
}

/// Server | iPhone: whose playback the widget controls, as the app's toggle.
struct SourceSwitch: View {
  var controls: WidgetControls
  var body: some View {
    HStack(spacing: 2) {
      if controls.hasServer {
        segment(.server, title: controls.serverName.isEmpty ? "Server" : controls.serverName,
          symbol: "hifispeaker.2", on: !controls.onThisIPhone)
      }
      segment(.iphone, title: "iPhone", symbol: "iphone", on: controls.onThisIPhone || !controls.hasServer)
    }.padding(2).background(.quaternary, in: Capsule())
  }
  private func segment(_ source: PlaybackSource, title: String, symbol: String, on: Bool) -> some View {
    Button(intent: SwitchSourceIntent(source)) {
      Label(title, systemImage: symbol).lineLimit(1)
        .font(.caption2.weight(on ? .semibold : .regular))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(on ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: Capsule())
        .foregroundStyle(on ? .primary : .secondary)
    }.buttonStyle(.plain)
      .accessibilityLabel(source == .server ? "Control \(title)" : "Control this iPhone")
      .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// Where the server plays now. A tap opens the list of outputs in the
/// widget itself; with none known yet, Where it plays in Melody.
struct OutputChip: View {
  var controls: WidgetControls
  var body: some View {
    if controls.outputs.isEmpty || controls.outputEngine.isEmpty {
      Link(destination: URL(string: "melody://outputs")!) { label }.accessibilityLabel("Where it plays")
    } else {
      Button(intent: ShowOutputsIntent(open: true)) { label }.buttonStyle(.plain)
        .accessibilityLabel("Where it plays: \(current)")
    }
  }
  private var current: String {
    controls.onThisIPhone ? "This iPhone" : controls.selectedOutput?.name ?? "Choose output"
  }
  private var label: some View {
    HStack(spacing: 4) {
      Image(systemName: controls.onThisIPhone ? "iphone" : controls.selectedOutput?.symbol ?? "hifispeaker")
      Text(current).lineLimit(1)
      Image(systemName: "chevron.up.chevron.down").imageScale(.small)
    }.font(.caption2).foregroundStyle(.secondary)
      .padding(.horizontal, 8).padding(.vertical, 4)
      .background(.quaternary, in: Capsule())
  }
}

/// The medium widget's list of outputs, in the server's order with its
/// icons: a tap plays there and closes the list.
struct OutputPicker: View {
  var controls: WidgetControls
  private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(controls.onThisIPhone ? "Play on \(controls.serverName)" : "Where it plays")
          .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button(intent: ShowOutputsIntent(open: false)) {
          Image(systemName: "xmark.circle.fill").font(.body).foregroundStyle(.secondary)
        }.buttonStyle(.plain).accessibilityLabel("Close")
      }
      LazyVGrid(columns: columns, spacing: 6) {
        ForEach(controls.outputs.prefix(controls.outputs.count > 6 ? 5 : 6)) { output in
          let current = output.selected && !controls.onThisIPhone
          Button(intent: ChooseOutputIntent(output.id, outputEngine: controls.outputEngine,
            playbackEngine: controls.playbackEngine)) {
            HStack(spacing: 6) {
              Image(systemName: output.symbol).frame(width: 16)
              Text(output.name).lineLimit(1)
              Spacer(minLength: 0)
            }.font(.caption.weight(current ? .semibold : .regular))
              .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
              .padding(.horizontal, 8).padding(.vertical, 6)
              .background(current ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary),
                in: RoundedRectangle(cornerRadius: 8))
              .contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(!output.online).opacity(output.online ? 1 : 0.4)
        }
        if controls.outputs.count > 6 {
          Link(destination: URL(string: "melody://outputs")!) {
            Label("More…", systemImage: "ellipsis").font(.caption)
              .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
          }
        }
      }
      Spacer(minLength: 0)
    }
  }
}

/// The server's outputs, each chosen with a tap: it plays there. On this
/// iPhone, choosing one switches to that server.
struct OutputList: View {
  var controls: WidgetControls
  var limit: Int
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(controls.onThisIPhone ? "Play on \(controls.serverName)" : "Where it plays")
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if controls.outputs.isEmpty {
        Text(controls.hasServer ? "Open Melody to list the outputs." : "Add your Melody server in the app.")
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach(controls.outputs.prefix(limit)) { output in
        Button(intent: ChooseOutputIntent(output.id, outputEngine: controls.outputEngine,
          playbackEngine: controls.playbackEngine)) {
          let current = output.selected && !controls.onThisIPhone
          HStack(spacing: 8) {
            Image(systemName: output.symbol)
              .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
              .frame(width: 20)
            Text(output.name).lineLimit(1).fontWeight(current ? .semibold : nil)
            Spacer(minLength: 0)
            if !output.online { Text("Offline").font(.caption2).foregroundStyle(.secondary) }
            if current { Image(systemName: "checkmark").foregroundStyle(.tint) }
          }.font(.subheadline).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!output.online || controls.outputEngine.isEmpty)
      }
      if controls.outputs.count > limit {
        Link("More in Melody", destination: URL(string: "melody://outputs")!).font(.caption)
      }
    }
  }
}

struct MelodyPlaybackWidgetView: View {
  @Environment(\.widgetFamily) private var family
  var entry: PlaybackEntry
  var body: some View {
    Group {
      if entry.picking && family != .systemLarge {
        OutputPicker(controls: entry.controls).padding(11)
      } else {
        player
      }
    }.widgetURL(URL(string: "melody://player"))
      .containerBackground(Color(UIColor.secondarySystemBackground), for: .widget)
  }
  private var player: some View {
    let state = entry.state
    let large = family == .systemLarge
    return VStack(spacing: 0) {
      // What plays, at the top.
      HStack(spacing: 10) {
        PlaybackArtwork(name: state.artwork).frame(width: large ? 64 : 40, height: large ? 64 : 40)
        VStack(alignment: .leading, spacing: 1) {
          Text(state.title).font(large ? .headline : .subheadline.weight(.semibold)).lineLimit(1)
          Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      Spacer(minLength: 2)
      // Back, play or pause, next: large, across the whole width.
      WideTransport(state: state, large: large)
      Spacer(minLength: 2)
      if large {
        Divider().padding(.vertical, 8)
        OutputList(controls: entry.controls, limit: 6).frame(maxWidth: .infinity, alignment: .leading)
        Spacer(minLength: 6)
      }
      // Whose playback, and where it plays, along the bottom edge.
      HStack(spacing: 6) {
        SourceSwitch(controls: entry.controls)
        Spacer(minLength: 0)
        if !large { OutputChip(controls: entry.controls) }
      }
    }.padding(large ? 14 : 11)
  }
}

/// The widget's transport: back and next at the edges, play or pause in the
/// middle, each a large target.
struct WideTransport: View {
  var state: PlaybackCard.ContentState
  var large = false
  var body: some View {
    HStack(spacing: 0) {
      button(.previous, "Previous", "backward.end.fill", size: large ? 30 : 26)
      Spacer(minLength: 0)
      button(state.playing ? .pause : .play, state.playing ? "Pause" : "Play",
        state.playing ? "pause.fill" : "play.fill", size: large ? 40 : 34)
      Spacer(minLength: 0)
      button(.next, "Next", "forward.end.fill", size: large ? 30 : 26)
    }.padding(.horizontal, large ? 18 : 14)
      .labelStyle(.iconOnly).buttonStyle(.plain)
      .disabled(state.entry.isEmpty)
  }
  private func button(_ action: PlaybackAction, _ title: String, _ symbol: String, size: CGFloat) -> some View {
    Button(intent: PlaybackButtonIntent(action, engine: state.engine, entry: state.entry)) {
      Label(title, systemImage: symbol).font(.system(size: size, weight: .semibold))
        .frame(width: 64, height: 46).contentShape(Rectangle())
    }
  }
}

struct MelodyPlaybackWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetFiles.kind, provider: PlaybackProvider()) { entry in
      MelodyPlaybackWidgetView(entry: entry)
    }.configurationDisplayName("Melody playback")
      .description("Play, pause and skip; switch between the server and this iPhone; choose where it plays.")
      .supportedFamilies([.systemMedium, .systemLarge])
      // Its own margins: the system's left little room for the controls.
      .contentMarginsDisabled()
  }
}
