import AVKit
import Intents
import MelodyCore
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct SearchView: View {
  @Environment(AppModel.self) private var model
  @State private var text = ""
  @State private var searchPresented = false
  @State private var albums: [CatalogueEntry] = []
  @State private var tracks: [CatalogueEntry] = []
  @State private var searching = false
  @State private var problem: String?
  var body: some View {
    List {
      if searching { ProgressView("Searching…") }
      if let problem { Text(problem).foregroundStyle(.secondary) }
      if model.browsingLocal {
        LocalSearchResults(text: text)
      } else if let session = model.selected {
        Section("Albums") {
          ForEach(albums) { album in
            NavigationLink {
              LibraryBrowser(session: session, title: album.title, kind: 2, album: album)
                .navigationTitle(album.title)
            } label: {
              HStack(spacing: 12) {
                CoverView(session: session, album: album.id).frame(width: 54)
                VStack(alignment: .leading) {
                  Text(album.title)
                  Text(album.artist).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
        Section("Tracks") {
          ForEach(tracks) { track in
            Button {
              model.play([track], session: session)
            } label: {
              TrackRow(title: track.title, artist: track.artist, duration: track.duration)
                .foregroundStyle(.primary)
            }
            .contextMenu {
              Button("Play next") {
                model.run { try await session.enqueue([track.queueEntry()], first: true) }
              }
            }
          }
        }
      }
    }.listStyle(.plain).searchable(text: $text, isPresented: $searchPresented, prompt: "Artist, album, track or year")
      .onAppear { if model.searchRequest > 0 { searchPresented = true } }
      .overlay { if text.isEmpty { ContentUnavailableView.search(text: "your music") } }
      .task(id: text + (model.selected?.id ?? "") + String(model.browsingLocal)) {
        guard !model.browsingLocal, !text.trimmingCharacters(in: .whitespaces).isEmpty,
          let session = model.selected
        else {
          albums = []
          tracks = []
          return
        }
        do {
          try await Task.sleep(for: .milliseconds(300))
          searching = true
          problem = nil
          defer { searching = false }
          let albumsResult = try await session.query(kind: 1, text: text)
          let tracksResult = try await session.query(kind: 2, text: text)
          if !Task.isCancelled {
            albums = albumsResult.items
            tracks = tracksResult.items
          }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
      }
  }
}

struct QueueView: View {
  @Environment(AppModel.self) private var model
  @State private var clear = false
  var body: some View {
    if model.browsingLocal {
      LocalQueueView()
    } else {
      serverQueue
    }
  }
  /// The row of the entry playing, found among Up Next and the queue.
  static func playingRow(_ entry: String, requests: [JSON], queue: [JSON]) -> String? {
    guard !entry.isEmpty else { return nil }
    if requests.contains(where: { $0["entry"].stringValue == entry }) { return "request-" + entry }
    if queue.contains(where: { $0["entry"].stringValue == entry }) { return "queue-" + entry }
    return nil
  }
  private var playingRow: String? {
    guard let session = model.followed else { return nil }
    return Self.playingRow(session.state["entry"].stringValue, requests: session.requests, queue: session.queue)
  }
  @ViewBuilder private var serverQueue: some View {
    ScrollViewReader { proxy in
      List {
        if let session = model.followed {
          if !session.requests.isEmpty {
            Section("Up Next") {
              ForEach(session.requests, id: \.identity) { entry in
                row(entry, session: session, request: true).id("request-" + entry["entry"].stringValue)
              }.onDelete { indexes in
                let ids = session.requests.enumerated().filter { !indexes.contains($0.offset) }.map {
                  $0.element["entry"]
                }
                session.perform("playback.set_requests", ["entries": .array(ids)])
              }
            }
          }
          Section("Queue · \(session.queue.count) tracks") {
            ForEach(session.queue, id: \.identity) { entry in
              row(entry, session: session, request: false).id("queue-" + entry["entry"].stringValue)
            }
            .onDelete { indexes in
              let entries = session.queue.enumerated().filter { !indexes.contains($0.offset) }.map(
                \.element)
              session.perform("playback.replace_queue", ["entries": .array(entries)])
            }
            .onMove { offsets, destination in
              var entries = session.queue
              entries.move(fromOffsets: offsets, toOffset: destination)
              session.perform("playback.replace_queue", ["entries": .array(entries)])
            }
          }
        }
      }.listStyle(.plain)
        // The track playing is always in view: on opening, and as it changes.
        .onAppear { if let playing = playingRow { proxy.scrollTo(playing, anchor: .center) } }
        .onChange(of: playingRow) { _, playing in
          guard let playing else { return }
          withAnimation { proxy.scrollTo(playing, anchor: .center) }
        }
    }
      .toolbar {
        ToolbarItemGroup(placement: .bottomBar) {
          EditButton()
          Spacer()
          Button("Clear queue", systemImage: "trash", role: .destructive) { clear = true }
        }
      }
      .confirmationDialog(
        "Clear the queue and stop playback?", isPresented: $clear, titleVisibility: .visible
      ) {
        Button("Clear queue", role: .destructive) {
          if let session = model.followed {
            model.run {
              try await session.command("playback.stop")
              try await session.command("playback.replace_queue", ["entries": []])
            }
          }
        }
      }
      .overlay {
        if model.followed?.queue.isEmpty != false && model.followed?.requests.isEmpty != false {
          ContentUnavailableView(
            "Nothing queued", systemImage: "music.note.list",
            description: Text("Play an album or add tracks to Up Next."))
        }
      }
      .refreshable { try? await model.followed?.refreshQueue() }
  }
  private func row(_ entry: JSON, session: EngineSession, request: Bool) -> some View {
    Button {
      session.perform("playback.play", ["entry": entry["entry"]])
    } label: {
      TrackRow(
        title: entry["title"].stringValue, artist: entry["group"]["artist"].stringValue,
        duration: entry["duration_ms"].intValue, active: session.state["entry"] == entry["entry"]
      ).foregroundStyle(.primary)
    }.listRowBackground(session.state["entry"] == entry["entry"] ? Color.accentColor.opacity(0.14) : nil)
  }
}

struct DownloadsView: View {
  @Environment(AppModel.self) private var model
  @State private var removing: KeptAlbum?
  var body: some View {
    List {
      if model.downloads.downloading != nil {
        VStack(alignment: .leading, spacing: 8) {
          ProgressView(
            value: Double(model.downloads.completed), total: Double(max(1, model.downloads.total)))
          HStack {
            Text("\(model.downloads.completed) of \(model.downloads.total) tracks")
            Spacer()
            Button("Pause") { model.downloads.cancel() }
          }.font(.caption)
        }
      }
      ForEach(model.downloads.albums) { album in
        NavigationLink {
          OfflineAlbumView(album: album)
        } label: {
          HStack {
            Image(systemName: album.complete ? "checkmark.circle.fill" : "arrow.down.circle")
              .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
              Text(album.album.title).font(.headline)
              Text(
                "\(album.album.artist) · \(album.tracks.filter(\.ready).count)/\(album.tracks.count) tracks"
              ).font(.caption).foregroundStyle(.secondary)
            }
          }
        }.swipeActions { Button("Remove", role: .destructive) { removing = album } }
      }
    }.listStyle(.plain)
      .overlay {
        if model.downloads.albums.isEmpty && model.downloads.downloading == nil {
          ContentUnavailableView(
            "Music that stays with you", systemImage: "arrow.down.circle",
            description: Text("Touch and hold an album in your library, then choose Keep offline."))
        }
      }
      .confirmationDialog(
        "Remove this downloaded album?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        titleVisibility: .visible
      ) {
        Button("Remove download", role: .destructive) {
          if let album = removing { Task { await model.downloads.remove(album) } }
          removing = nil
        }
      }
  }
}
struct OfflineAlbumView: View {
  @Environment(AppModel.self) private var model
  let album: KeptAlbum
  var body: some View {
    List {
      Button("Play on this iPhone", systemImage: "play.fill") { model.playOffline(album) }.disabled(
        !album.tracks.contains(where: \.ready))
      if !album.complete,
        let session = model.sessions.first(where: { $0.info["id"].stringValue == album.engineID })
      {
        Button("Resume download", systemImage: "arrow.down.circle") {
          model.downloads.download(album.album, from: session, metered: model.discovery.metered)
        }
      }
      ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
        Button {
          model.playOffline(album, index: index)
        } label: {
          HStack {
            TrackRow(
              title: track.item.title, artist: track.item.artist, number: index + 1,
              duration: track.item.duration)
            if !track.ready {
              Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
            }
          }.foregroundStyle(.primary)
        }.disabled(!track.ready)
        .contextMenu {
          if track.ready { LocalRatingMenu(item: LocalItem(album: album.id, index: index)) }
        }
      }
    }.navigationTitle(album.album.title)
  }
}

struct PlayerView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var showLyrics = false
  @State private var seeking = false
  @State private var target: Double = 0
  var body: some View {
    @Bindable var model = model
    GeometryReader { geometry in
      let session = model.local ? nil : model.followed
      // Leave room for the controls and pinned output bar before sizing the cover.
      let artworkSize = min(geometry.size.width - 40, max(96, geometry.size.height - 385))
      ScrollView {
        VStack(spacing: 10) {
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text("NOW PLAYING").font(.caption.weight(.semibold)).tracking(2)
              Text(model.local ? "On this iPhone" : model.followed?.displayName ?? "Melody").font(
                .caption
              ).foregroundStyle(.secondary)
            }
            Spacer()
            Button(showLyrics ? "Hide lyrics" : "Lyrics", systemImage: "quote.bubble") {
              showLyrics.toggle()
            }.buttonStyle(.bordered).accessibilityIdentifier("lyrics-toggle")
            Button("Close", systemImage: "chevron.down") { dismiss() }.labelStyle(.iconOnly)
          }.padding(.top, 8)
          Group {
            if let image = model.cover {
              Image(uiImage: image).resizable().scaledToFit()
            } else {
              RoundedRectangle(cornerRadius: 20).fill(.quaternary).overlay {
                Image(systemName: "opticaldisc").font(.system(size: 90)).foregroundStyle(.tertiary)
              }
            }
          }.overlay {
            if showLyrics { LyricsOverlay().accessibilityIdentifier("lyrics-overlay") }
          }.frame(width: artworkSize, height: artworkSize).clipShape(RoundedRectangle(cornerRadius: 20)).shadow(
            color: .black.opacity(0.16), radius: 12, y: 6)
          VStack(alignment: .leading, spacing: 3) {
            Text(model.title).font(.title2.bold()).lineLimit(2).textSelection(.enabled)
            Text(model.artist).font(.subheadline).lineLimit(1).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
          TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack(spacing: 6) {
              Slider(
                value: Binding(
                  get: { seeking ? target : min(model.position, max(1, model.duration)) },
                  set: { target = $0 }), in: 0...max(1, model.duration),
                onEditingChanged: { editing in
                  seeking = editing
                  if !editing { model.seek(target) }
                }
              ).accessibilityLabel("Playback position")
              HStack {
                Text(time(seeking ? target : model.position))
                Spacer()
                Text("−" + time(max(0, model.duration - (seeking ? target : model.position))))
              }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
          }
          HStack(spacing: 0) {
            Group {
              if let session {
                Menu {
                  ForEach(["off", "track", "album", "automatic"], id: \.self) { mode in
                    Button("ReplayGain: " + mode.capitalized) { session.replayGain(mode) }
                  }
                } label: {
                  Text("RG").font(.caption.bold()).frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("ReplayGain")
              } else {
                Color.clear.frame(height: 1).accessibilityHidden(true)
              }
            }.frame(maxWidth: .infinity)
            HStack(spacing: 12) {
              Button("Previous", systemImage: "backward.end.fill") { model.previous() }
              Button(
                model.playing ? "Pause" : "Play",
                systemImage: model.playing ? "pause.fill" : "play.fill"
              ) { model.toggle() }.font(.system(size: 39))
              Button("Next", systemImage: "forward.end.fill") { model.next() }
            }.labelStyle(.iconOnly).font(.title).buttonStyle(.plain)
            Color.clear.frame(height: 1).frame(maxWidth: .infinity).accessibilityHidden(true)
          }
          HStack(spacing: 0) {
            Group {
              if let session {
                Button("Shuffle", systemImage: "shuffle") {
                  session.perform(
                    "playback.set_modes", ["random": .bool(!session.state["modes"]["random"].boolValue)]
                  )
                }.tint(session.state["modes"]["random"].boolValue ? .accentColor : .secondary)
              }
            }.frame(maxWidth: .infinity)
            if model.local, model.offline, model.localQueue.indices.contains(model.localPosition) {
              LocalRatingMenu(item: model.localQueue[model.localPosition], showsStars: true)
                .buttonStyle(.plain)
            } else if !model.local, let track = model.followed?.track, !track["path"].isNull {
              TrackRatingStars(rating: Int(track["rating"].intValue))
            }
            Group {
              if let session {
                Button(
                  "Repeat",
                  systemImage: session.state["modes"]["single"].intValue > 0 ? "repeat.1" : "repeat"
                ) {
                  session.perform(
                    "playback.set_modes", ["repeat": .bool(!session.state["modes"]["repeat"].boolValue)]
                  )
                }.tint(session.state["modes"]["repeat"].boolValue ? .accentColor : .secondary)
              }
            }.frame(maxWidth: .infinity)
          }.labelStyle(.iconOnly).font(.title3)
          if let session {
            HStack {
              Image(systemName: "speaker.fill")
              Slider(
                value: Binding(
                  get: { session.state["volume_percent"].doubleValue },
                  set: { session.perform("playback.set_volume", ["percent": .int(Int($0))]) }),
                in: 0...100, step: 1
              ).accessibilityLabel("Output volume")
              Image(systemName: "speaker.wave.3.fill")
            }.foregroundStyle(.secondary)
          }
        }.padding(.horizontal, 20)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HStack(spacing: 8) {
          AirPlayPicker().frame(width: 44, height: 44)
          if let session {
            Button {
              model.showOutputs = true
            } label: {
              Label(
                session.outputs.first(where: { $0["selected"].boolValue })?["name"].stringValue
                  ?? "Choose output", systemImage: "hifispeaker"
              ).lineLimit(1)
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("now-playing-output")
            Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
          } else {
            Text("AirPlay & Bluetooth").font(.caption).foregroundStyle(.secondary)
            Spacer()
          }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .background(.bar)
      }
    }.modifier(MelodyBackground()).sheet(isPresented: $model.showOutputs) {
      OutputsView().presentationDetents([.medium, .large])
    }
  }
}

struct AirPlayPicker: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView()
    view.prioritizesVideoDevices = false
    return view
  }
  func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

struct OutputsView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      List {
        if model.offline { Label("Offline music plays on this iPhone", systemImage: "iphone") }
        if let session = model.followed {
          ForEach(session.outputs, id: \.identity) { output in
            Button {
              model.run {
                try await model.selectPlaybackOutput(output["id"].stringValue, engine: session.id)
                dismiss()
              }
            } label: {
              HStack {
                // The icon the server gives it (ADR-0361), as SF Symbols.
                Image(systemName: OutputSymbol.name(icon: output["icon"].stringValue,
                  id: output["id"].stringValue, local: output["local"].boolValue))
                  .frame(width: 26)
                Text(output["name"].stringValue)
                Spacer()
                if output["selected"].boolValue { Image(systemName: "checkmark") }
              }
            }.disabled(!model.outputAvailable(output))
          }
        }
      }.navigationTitle("Where it plays").toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }.task { try? await model.followed?.refreshOutputs() }
    }
  }
}

struct SetupView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var address = ""
  @State private var password = ""
  @State private var problem: String?
  var body: some View {
    NavigationStack {
      Form {
        Section {
          VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "music.note.house.fill").font(.system(size: 42)).foregroundStyle(
              .tint)
            Text("Your music. Your speakers.").font(.title2.bold())
            Text(
              "Connect to the Melody engine that holds your library. Play on your speakers, this iPhone, or keep albums for later."
            ).foregroundStyle(.secondary)
          }.padding(.vertical, 12)
        }
        if !model.discovery.engines.isEmpty {
          Section("Nearby engines") {
            ForEach(model.discovery.engines) { engine in
              Button {
                name = engine.name
                model.resolver.resolve(name: engine.name) { address = $0 }
              } label: {
                Label(engine.name, systemImage: "server.rack")
              }
            }
          }
        }
        Section("Connection") {
          TextField("Name (optional)", text: $name)
          TextField("Host:port or wss:// address", text: $address).textInputAutocapitalization(
            .never
          ).autocorrectionDisabled().keyboardType(.URL)
          SecureField("Melody password", text: $password)
        }
        if let problem { Section { Text(problem).foregroundStyle(.red) } }
        Section {
          Button("Connect") {
            do {
              try model.saveProfile(name: name, address: address, password: password)
              dismiss()
            } catch { problem = error.localizedDescription }
          }
          .frame(maxWidth: .infinity)
          .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } footer: {
          Text(
            "Use your server's Melody password, not your iPhone passcode. Passwords are stored in Keychain. For remote access, use a VPN or your engine's wss:// proxy address."
          )
        }
      }.navigationTitle("Add Melody engine").toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
  }
}

struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    @Bindable var model = model
    NavigationStack {
      Form {
        Section("Engines") {
          ForEach(model.sessions) { session in
            VStack(alignment: .leading) {
              Text(session.displayName)
              Text(session.profile.address).font(.caption).foregroundStyle(.secondary)
              Text(session.status).font(.caption).foregroundStyle(
                session.connected ? .green : .secondary)
            }
          }.onDelete { indexes in
            for index in indexes.sorted(by: >) { model.removeProfile(model.sessions[index]) }
          }
          Button("Add engine…") {
            dismiss()
            model.showSetup = true
          }
        }
        Section("This iPhone as an output") {
          Toggle("Offer this iPhone to engines", isOn: $model.phoneEnabled).onChange(
            of: model.phoneEnabled
          ) { _, _ in model.updatePhone() }
          TextField("Speaker name", text: $model.phoneName).onSubmit { model.updatePhone() }
        }
        Section("Apple Watch") {
          Text(model.watchConnectionStatus).accessibilityIdentifier("watch-connection-status")
          Text("To install the companion, open the Watch app on your iPhone and find Melody under Available Apps.")
            .font(.footnote).foregroundStyle(.secondary)
        }
        #if MELODY_CARPLAY
          Section("CarPlay") {
            Button("Allow Siri Playback") {
              INPreferences.requestSiriAuthorization { _ in }
            }
            Text("Ask Siri to play a downloaded playlist, album, artist or track in Melody.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        #endif
        LibraryExportSection()
        Section("Offline albums") {
          Toggle(
            "Download on Wi-Fi only",
            isOn: Binding(get: { model.downloads.wifiOnly }, set: { model.downloads.wifiOnly = $0 })
          )
          Picker(
            "Download quality",
            selection: Binding(
              get: { model.downloads.bitrate }, set: { model.downloads.bitrate = $0 })
          ) {
            Text("Opus 128 kbps").tag(128)
            Text("Opus 192 kbps").tag(192)
            Text("Opus 256 kbps").tag(256)
          }
        }
        Section {
          Text(
            "iPhone streams use originals on Wi-Fi and Opus 128 kbps on mobile data. Offline albums stay playable without the engine."
          ).font(.footnote).foregroundStyle(.secondary)
        }
        Section("About") {
          LabeledContent("Melody for iOS", value: "0.1.0")
          Text(
            "GPL-3.0-only. Based on Carnager's Melody Android client. Opus decoding uses libopus 1.5.2 (BSD license)."
          ).font(.footnote).foregroundStyle(.secondary)
        }
      }.navigationTitle("Settings").toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            model.updatePhone()
            dismiss()
          }
        }
      }
    }
  }
}

struct LibraryExportSection: View {
  @Environment(AppModel.self) private var model
  @State private var code = ""
  var body: some View {
    let export = model.libraryExport
    @Bindable var bindable = export
    Section {
      if export.paired {
        LabeledContent("Paired with", value: export.destinationName.isEmpty ? "Library export" : export.destinationName)
        LabeledContent("Server", value: export.address)
        if export.syncing {
          VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(export.completed), total: Double(max(export.total, 1)))
            Text("\(export.completed) of \(export.total) collected").font(.footnote).foregroundStyle(.secondary)
          }
          Button("Stop", role: .destructive) { export.cancel() }
        } else {
          Button("Sync now", systemImage: "arrow.down.circle") {
            export.sync(into: model.downloads) { engine, path in
              await model.exportCover(engine: engine, path: path)
            }
          }.accessibilityIdentifier("library-export-sync")
          if let waiting = export.waiting {
            Text(waiting == 0 ? "Everything prepared is on this iPhone." : "\(waiting) tracks waiting to be collected.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if let last = export.lastSync {
          LabeledContent("Last sync", value: last.formatted(.relative(presentation: .named)))
        }
        Button("Unpair", role: .destructive) { export.forget() }
      } else {
        if !export.found.isEmpty {
          ForEach(export.found, id: \.self) { address in
            Button {
              export.address = address
            } label: {
              Label(address, systemImage: export.address == address ? "checkmark.circle.fill" : "server.rack")
            }
          }
        }
        TextField("Server address", text: $bindable.address)
          .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        if !export.choices.isEmpty {
          Text("Which destination is this iPhone?").font(.footnote)
          ForEach(export.choices, id: \.id) { choice in
            Button(choice.name) { Task { await export.pair(engines: model.sessions, destination: choice.id) } }
          }
        } else {
          Button {
            Task { await export.pair(engines: model.sessions) }
          } label: {
            if export.pairing { ProgressView() } else { Text("Pair with my Melody password") }
          }
          .disabled(export.address.isEmpty || export.pairing || model.sessions.isEmpty)
          .accessibilityIdentifier("library-export-pair")
        }
        DisclosureGroup("Pair with a code instead") {
          TextField("Pairing code", text: $code).keyboardType(.numberPad)
            .accessibilityIdentifier("library-export-code")
          Button("Pair with code") { Task { await export.pair(code: code) } }
            .disabled(code.filter(\.isNumber).count != 6 || export.address.isEmpty)
        }
      }
      if let problem = export.problem {
        Text(problem).font(.footnote).foregroundStyle(.red)
      }
    } header: {
      Text("Library export")
    } footer: {
      Text(export.paired
        ? "Tracks prepared for this iPhone by the Library export plugin. Each is checked before it is kept, and appears in Downloads."
        : "Pairs using the password you already gave Melody for this server's engine. The iPhone must be on the same network as the server.")
    }
    .task {
      export.browse()
      if export.paired { await export.check() } else { await export.pairAutomatically(engines: model.sessions) }
    }
    .onChange(of: export.address) { _, _ in
      Task { await export.pairAutomatically(engines: model.sessions) }
    }
    .onDisappear { export.stopBrowsing() }
  }
}
