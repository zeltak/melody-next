// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

@main struct MelodyWatchApp: App {
  @State private var remote = WatchRemote()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      WatchPlayer().environment(remote).tint(.blue)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { remote.setActive(phase == .active) }
        .onChange(of: phase) { _, value in remote.setActive(value == .active) }
    }
  }
}

struct WatchPlayer: View {
  @Environment(WatchRemote.self) private var remote
  @FocusState private var crownFocused: Bool
  @State private var volume = 0.0
  @State private var showOutputs = false
  /// When the Crown last moved: until it has been still a while, the
  /// volume shown is the Crown's, not the iPhone's -- whose reply can still
  /// carry the volume from before, and turned it back.
  @State private var lastTurn = Date.distantPast
  private static let settle: Duration = .seconds(2)
  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text("Melody").font(.caption.weight(.semibold)).foregroundStyle(.blue)
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") { remote.refresh() }
          .labelStyle(.iconOnly).buttonStyle(.plain).disabled(remote.busy)
      }
      VStack(spacing: 5) {
        Text(remote.snapshot.title).font(.headline).lineLimit(2)
        Text(remote.snapshot.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }.frame(maxWidth: .infinity, minHeight: 40)
      HStack(spacing: 14) {
        Button {
          remote.send(remote.snapshot.playing ? .pause : .play)
        } label: {
          Image(systemName: remote.snapshot.playing ? "pause.fill" : "play.fill")
            .font(.system(size: 34, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 56)
        }.accessibilityLabel(remote.snapshot.playing ? "Pause" : "Play")
        Button { remote.send(.next) } label: {
          Image(systemName: "forward.end.fill").font(.system(size: 28, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
        }.accessibilityLabel("Next")
      }.buttonStyle(.bordered).disabled(remote.busyControls || !remote.reachable || remote.snapshot.entry.isEmpty)
      HStack(spacing: 4) {
        Text(remote.snapshot.volume == nil ? "Volume unavailable" : "\(Int(volume))% · Crown")
          .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button {
          remote.cancelPendingVolume()
          crownFocused = false
          showOutputs = true
        } label: {
          Image(systemName: "hifispeaker").font(.title3).frame(width: 44, height: 40)
        }.buttonStyle(.plain).accessibilityLabel("Where it plays")
          .accessibilityValue(remote.snapshot.engine == "offline" ? "This iPhone"
            : remote.snapshot.outputs?.first(where: \.selected)?.name ?? "")
      }
      if let problem = remote.problem {
        Text(problem).font(.caption2).foregroundStyle(.orange).lineLimit(2)
      } else if !remote.reachable {
        Text("Connecting to iPhone…").font(.caption2).foregroundStyle(.secondary)
      }
    }.padding(.horizontal, 10).focusable().focused($crownFocused)
      .digitalCrownRotation(Binding(get: { volume }, set: { value in
        volume = value
        lastTurn = .now
        remote.queueVolume(Int(value.rounded()))
      }), from: 0, through: 100, by: 5, sensitivity: .medium,
        isContinuous: false, isHapticFeedbackEnabled: true)
      .onAppear { crownFocused = true; adoptVolume() }
      .onChange(of: remote.snapshot) { _, _ in adoptVolume() }
      // Still for a while: the iPhone's volume is the truth again.
      .task(id: lastTurn) {
        do { try await Task.sleep(for: Self.settle) } catch { return }
        adoptVolume()
      }
      // The Crown is the volume's whenever no picker is open.
      .onChange(of: crownFocused) { _, focused in if !focused && !showOutputs { crownFocused = true } }
      .onChange(of: remote.busy) { _, busy in if !busy && !showOutputs && !crownFocused { crownFocused = true } }
      .onChange(of: showOutputs) { _, showing in crownFocused = !showing }
      .sheet(isPresented: $showOutputs) { WatchOutputsView().environment(remote).preferredColorScheme(.dark) }
      .onOpenURL { _ in crownFocused = true; remote.refresh() }
      .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in
        crownFocused = true
        remote.refresh()
      }
  }
  private func adoptVolume() {
    guard Date().timeIntervalSince(lastTurn) >= 2, !remote.adjustingVolume,
      let value = remote.snapshot.volume else { return }
    volume = Double(value)
  }
}

struct WatchOutputsView: View {
  @Environment(WatchRemote.self) private var remote
  @Environment(\.dismiss) private var dismiss
  @State private var needsRefresh = true
  var body: some View {
    NavigationStack {
      List {
        let snapshot = remote.snapshot
        if snapshot.engine == "offline" {
          Label("Downloads play on this iPhone", systemImage: "iphone")
        }
        if let engine = snapshot.outputEngine {
          Section(engine.name) {
            if !engine.connected {
              Text("Server disconnected").foregroundStyle(.secondary)
            } else {
              ForEach(snapshot.outputs ?? []) { output in
                Button {
                  remote.send(.selectOutput, output: output.id, outputEngine: engine.id,
                    playbackEngine: snapshot.engine)
                } label: {
                  HStack {
                    Text(output.name)
                    Spacer()
                    if !output.online { Text("Offline").font(.caption2).foregroundStyle(.secondary) }
                    else if output.selected { Image(systemName: "checkmark").foregroundStyle(.blue) }
                  }
                }.disabled(!output.online || remote.busy || !remote.reachable)
              }
              if snapshot.outputs?.isEmpty != false && !remote.busy {
                Text("No outputs available").foregroundStyle(.secondary)
              }
            }
          }
        } else if !remote.busy {
          Text("Open Melody on your iPhone to connect to a server.").foregroundStyle(.secondary)
        }
        if remote.busy { ProgressView() }
        if let problem = remote.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
      }.navigationTitle("Where it plays")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear { refreshWhenReady() }
        .onChange(of: remote.busy) { _, _ in refreshWhenReady() }
        .onChange(of: remote.reachable) { _, _ in refreshWhenReady() }
    }
  }
  private func refreshWhenReady() {
    guard needsRefresh, !remote.busy, remote.reachable else { return }
    needsRefresh = false
    remote.send(.outputs)
  }
}
