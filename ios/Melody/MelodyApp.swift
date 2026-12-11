import AVKit
import MelodyCore
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

@main struct MelodyApp: App {
  @UIApplicationDelegateAdaptor(MelodyAppDelegate.self) private var appDelegate
  @State private var model = AppModel.shared
  @Environment(\.scenePhase) private var phase
  init() {
    MelodyTheme.configure()
    AppModel.shared.activateWatch()
    MelodyShortcuts.updateAppShortcutParameters()
  }
  var body: some Scene {
    WindowGroup {
      RootView().environment(model).tint(MelodyTheme.accent)
        .modifier(MelodyBackground())
        .task { model.start() }
        .onOpenURL { url in
          guard url.scheme == "melody" else { return }
          if url.host == "player" { model.showPlayer = true }
          // The widget's output row: Where it plays.
          if url.host == "outputs" { model.showOutputs = true }
          if url.host == "search" { model.openSearch() }
        }
        .onChange(of: phase) { _, phase in if phase == .active { model.foreground() } }
        .onChange(of: model.discovery.metered) { _, _ in model.networkChanged() }
    }
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    TabView(selection: $model.selectedTab) {
      NavigationStack {
        LibraryHome().navigationTitle("Library").toolbar { controls }.modifier(PlayerInset()).modifier(MelodyBackground())
      }.tabItem { Label("Library", systemImage: "square.stack") }.tag(AppModel.Tab.library)
      NavigationStack {
        SearchView().navigationTitle("Search").toolbar { controls }.modifier(PlayerInset()).modifier(MelodyBackground())
      }.id(model.searchRequest).tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(AppModel.Tab.search)
      NavigationStack {
        QueueView().navigationTitle("Queue").toolbar { controls }.modifier(PlayerInset()).modifier(MelodyBackground())
      }.tabItem { Label("Queue", systemImage: "list.bullet") }.tag(AppModel.Tab.queue)
      NavigationStack {
        DownloadsView().navigationTitle("Downloads").toolbar { controls }.modifier(PlayerInset()).modifier(MelodyBackground())
      }.tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag(AppModel.Tab.downloads)
    }
    .sheet(isPresented: $model.showSettings) { SettingsView() }
    .sheet(isPresented: $model.showSetup) { SetupView() }
    .sheet(isPresented: $model.showPlayer) { PlayerView().presentationDragIndicator(.visible) }
    .sheet(
      isPresented: Binding(
        get: { model.showOutputs && !model.showPlayer }, set: { model.showOutputs = $0 })
    ) { OutputsView().presentationDetents([.medium, .large]) }
    .alert(
      "Melody",
      isPresented: Binding(
        get: {
          model.problem != nil || model.downloads.problem != nil
            || model.speaker.localProblem != nil
        },
        set: {
          if !$0 {
            model.problem = nil
            model.downloads.problem = nil
            model.speaker.localProblem = nil
          }
        })
    ) {
      Button("OK", role: .cancel) {
        model.problem = nil
        model.downloads.problem = nil
        model.speaker.localProblem = nil
      }
    } message: {
      Text(model.problem ?? model.downloads.problem ?? model.speaker.localProblem ?? "")
    }
  }
  @ToolbarContentBuilder private var controls: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      // Tap: switch between this iPhone's downloads and the engine browsed
      // last. Touch and hold: every engine.
      Menu {
        ForEach(model.sessions) { session in
          Button {
            model.choose(engine: session.id)
          } label: {
            Label(
              session.displayName,
              systemImage: !model.browsingLocal && model.selected?.id == session.id ? "checkmark" : "server.rack")
          }
        }
        Button {
          model.choose(engine: AppModel.thisIPhone)
        } label: {
          Label(
            "On this iPhone (\(model.downloads.albums.count) albums)",
            systemImage: model.browsingLocal ? "checkmark" : "iphone")
        }
        Divider()
        Button("Add engine…", systemImage: "plus") { model.showSetup = true }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: model.browsingLocal ? "iphone" : "server.rack")
          Text(model.sourceName).lineLimit(1)
          Image(systemName: "arrow.left.arrow.right").font(.caption2).foregroundStyle(.secondary)
        }.font(.subheadline)
      } primaryAction: {
        model.toggleSource()
      }
      .accessibilityLabel("Library: \(model.sourceName)")
      .accessibilityHint("Tap to switch between this iPhone and your engine; touch and hold for every engine")
      .accessibilityIdentifier("library-source")
    }
    ToolbarItem(placement: .topBarTrailing) {
      Button("Settings", systemImage: "slider.horizontal.3") { model.showSettings = true }
    }
  }
}

private struct PlayerInset: ViewModifier {
  func body(content: Content) -> some View {
    content.safeAreaInset(edge: .bottom, spacing: 0) {
      MiniPlayer().padding(.horizontal, 12).padding(.bottom, 8).background(.bar)
    }
  }
}

struct MiniPlayer: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    GeometryReader { geometry in
      let artworkWidth = min(84, max(64, geometry.size.width * 0.2))
      let controlSpace = geometry.size.width - 2 * artworkWidth - 16
      let spacing: CGFloat = controlSpace < 200 ? 8 : 18
      let buttonWidth = min(56, max(44, (controlSpace - 2 * spacing) / 3))
      ZStack(alignment: .leading) {
        Button { model.showPlayer = true } label: {
          Group {
            if let image = model.cover {
              Image(uiImage: image).resizable().scaledToFill()
            } else {
              Rectangle().fill(.quaternary).overlay {
                Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary)
              }
            }
          }.frame(width: artworkWidth, height: geometry.size.height).clipped()
        }.buttonStyle(.plain).accessibilityLabel("Open Now Playing artwork")
          .accessibilityIdentifier("compact-artwork")

        VStack(spacing: 0) {
          Button { model.showPlayer = true } label: {
            VStack(spacing: 4) {
              Text(model.title).font(.headline).lineLimit(1)
              Text(model.artist.isEmpty ? (model.local ? "On this iPhone" : model.followed?.status ?? "Add an engine to get started") : model.artist)
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Rectangle())
          }.buttonStyle(.plain).padding(.horizontal, artworkWidth + 8)
            .accessibilityIdentifier("compact-now-playing")

          HStack(spacing: spacing) {
            Button { model.previous() } label: {
              Label("Previous", systemImage: "backward.end.fill")
                .frame(width: buttonWidth, height: 56).contentShape(Rectangle())
            }
            Button { model.toggle() } label: {
              Label(model.playing ? "Pause" : "Play", systemImage: model.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 38, weight: .semibold))
                .frame(width: buttonWidth, height: 56).contentShape(Rectangle())
            }
            Button { model.next() } label: {
              Label("Next", systemImage: "forward.end.fill")
                .frame(width: buttonWidth, height: 56).contentShape(Rectangle())
            }
          }.labelStyle(.iconOnly).font(.system(size: 29, weight: .semibold))
            .buttonStyle(.plain).frame(maxWidth: .infinity).padding(.bottom, 4)
        }.padding(.top, 6)

        VStack(spacing: 0) {
          Button("Open Now Playing", systemImage: "chevron.up") { model.showPlayer = true }
            .font(.caption).foregroundStyle(.secondary).frame(width: 44, height: 44)
          Spacer(minLength: 0)
          if model.browsingLocal {
            // On this iPhone: it plays here, and nothing here reaches a server.
            Image(systemName: "iphone").font(.title3).foregroundStyle(.secondary).frame(width: 44, height: 56)
              .accessibilityLabel("Plays on this iPhone")
          } else {
            Button("Where it plays", systemImage: model.offline ? "iphone" : "hifispeaker") {
              model.showOutputs = true
            }.font(.title3).frame(width: 44, height: 56)
          }
        }.labelStyle(.iconOnly).buttonStyle(.plain).padding(.vertical, 4)
          .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4)
      }
    }.frame(height: 124).background(MelodyTheme.surface)
      .clipShape(RoundedRectangle(cornerRadius: 15))
      .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.07)))
  }
}

@MainActor final class CoverCache {
  static let shared = CoverCache()
  let images = NSCache<NSString, UIImage>()
  init() {
    images.totalCostLimit = 32 * 1024 * 1024
    images.countLimit = 200
  }
}
struct CoverView: View {
  let session: EngineSession
  let album: String
  var path: String? = nil
  @State private var image: UIImage?
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10).fill(.quaternary)
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "opticaldisc").font(.largeTitle).foregroundStyle(.tertiary)
      }
    }.aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
      .task(id: session.id + album + (path ?? "") + String(session.catalogueRevision)) {
        let key =
          (session.id + album + (path ?? "") + String(session.catalogueRevision)) as NSString
        if let cached = CoverCache.shared.images.object(forKey: key) {
          image = cached
          return
        }
        if let data = try? await session.cover(album: album.isEmpty ? nil : album, path: path),
          let result = UIImage(data: data), !Task.isCancelled
        {
          image = result
          CoverCache.shared.images.setObject(
            result, forKey: key,
            cost: (result.cgImage?.bytesPerRow ?? 0) * (result.cgImage?.height ?? 0))
        }
      }
  }
}

struct LibraryHome: View {
  @Environment(AppModel.self) private var model
  @State private var selection = 0
  var body: some View {
    VStack(spacing: 0) {
      Picker("Browse", selection: $selection) {
        Text("Artists").tag(0)
        Text("Albums").tag(1)
        Text("Recent").tag(2)
        Text(model.browsingLocal ? "Playlists" : "Lists").tag(3)
      }.pickerStyle(.segmented).padding()
      if model.browsingLocal {
        LocalLibrary(selection: selection)
      } else if let session = model.selected {
        if selection == 3 {
          EngineListsView(session: session)
        } else {
          LibraryBrowser(
            session: session, title: selection == 0 ? "Artists" : "Albums",
            kind: selection == 0 ? 0 : 1, newest: selection == 2
          ).id(session.id + String(selection))
        }
      } else {
        ContentUnavailableView(
          "Your music, wherever it plays", systemImage: "music.note.house",
          description: Text(
            "Add your Melody engine to browse its library, or open Downloads to listen offline."))
      }
    }
  }
}

struct LibraryBrowser: View {
  @Environment(AppModel.self) private var model
  let session: EngineSession
  let title: String
  let kind: Int
  var artist: String? = nil
  var album: CatalogueEntry? = nil
  var newest = false
  @State private var entries: [CatalogueEntry] = []
  @State private var more = false
  @State private var loading = false
  @State private var error: String?
  var body: some View {
    Group {
      if entries.isEmpty && loading {
        ProgressView("Loading your library…")
      } else if let error, entries.isEmpty {
        ContentUnavailableView {
          Label("Library unavailable", systemImage: "wifi.exclamationmark")
        } description: {
          Text(error)
        } actions: {
          Button("Try again") { Task { await load() } }
        }
      } else if kind == 1 {
        ScrollView {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 145), spacing: 18)], alignment: .leading,
            spacing: 24
          ) {
            ForEach(entries) { item in
              NavigationLink {
                LibraryBrowser(session: session, title: item.title, kind: 2, album: item)
                  .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
              } label: {
                VStack(alignment: .leading, spacing: 6) {
                  CoverView(session: session, album: item.id)
                  Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .foregroundStyle(.primary)
                  Text([item.artist, item.year].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
              }.buttonStyle(.plain).contextMenu { albumActions(item) }
            }
          }.padding()
          if more { Button("Load more albums") { Task { await load(append: true) } }.padding() }
        }
      } else {
        List {
          if let album {
            HStack(spacing: 16) {
              CoverView(session: session, album: album.id).frame(width: 100)
              VStack(alignment: .leading, spacing: 8) {
                Text(album.artist).font(.headline)
                Text("\(album.year) · \(entries.count) tracks").foregroundStyle(.secondary)
                Button("Play album", systemImage: "play.fill") { play(0) }.buttonStyle(
                  .borderedProminent)
              }
            }.listRowSeparator(.hidden)
            Button("Keep album offline", systemImage: "arrow.down.circle") {
              model.downloads.download(album, from: session, metered: model.discovery.metered)
            }
          }
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, item in
            if kind == 0 {
              NavigationLink {
                LibraryBrowser(session: session, title: item.title, kind: 1, artist: item.id)
                  .navigationTitle(item.title)
              } label: {
                HStack {
                  Text(item.title)
                  Spacer()
                  Text("\(item.raw["albums"].intValue) albums").font(.caption).foregroundStyle(
                    .secondary)
                }
              }.accessibilityIdentifier("artist-row-" + item.id)
            } else {
              Button {
                play(index)
              } label: {
                TrackRow(
                  title: item.title, artist: item.artist,
                  number: Int(item.raw["track_number"].intValue), duration: item.duration
                ).foregroundStyle(.primary)
              }
              .contextMenu { trackActions(item) }
            }
          }
          if more { Button("Load more") { Task { await load(append: true) } } }
          if loading { ProgressView() }
        }.listStyle(.plain)
      }
    }
    .task(id: "\(session.catalogueRevision)-\(session.connected)") { await load() }
    .refreshable { await load() }
    .overlay {
      if entries.isEmpty && !loading && error == nil {
        ContentUnavailableView(
          "No music here yet", systemImage: "opticaldisc",
          description: Text("Refresh the library in Trackknife, then pull to refresh here."))
      }
    }
  }
  private func load(append: Bool = false) async {
    guard !loading else { return }
    loading = true
    error = nil
    defer { loading = false }
    do {
      let page = try await session.query(
        kind: kind, artist: artist, album: album?.id, newest: newest,
        offset: append ? entries.count : 0)
      if Task.isCancelled { return }
      entries = append ? entries + page.items : page.items
      more = page.more
    } catch is CancellationError {} catch { self.error = error.localizedDescription }
  }
  private func play(_ index: Int) {
    guard let album else {
      model.play(entries, session: session, index: index)
      return
    }
    model.run {
      let tracks = try await session.albumTracks(album)
      model.play(tracks, session: session, index: index)
    }
  }
  @ViewBuilder private func albumActions(_ item: CatalogueEntry) -> some View {
    Button("Play album", systemImage: "play") {
      model.run {
        let tracks = try await session.albumTracks(item)
        model.play(tracks, session: session)
      }
    }
    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
      model.run {
        try await session.enqueue(
          try await session.albumTracks(item).map { $0.queueEntry() }, first: true)
      }
    }
    Button("Keep offline", systemImage: "arrow.down.circle") {
      model.downloads.download(item, from: session, metered: model.discovery.metered)
    }
    RatingMenu(item: item, session: session, album: true)
  }
  @ViewBuilder private func trackActions(_ item: CatalogueEntry) -> some View {
    Button("Play next") {
      model.run { try await session.enqueue([item.queueEntry()], first: true) }
    }
    Button("Add to Up Next") {
      model.run { try await session.enqueue([item.queueEntry()], first: false) }
    }
    RatingMenu(item: item, session: session, album: false)
  }
}

struct RatingMenu: View {
  let item: CatalogueEntry
  let session: EngineSession
  let album: Bool
  var body: some View {
    Menu("Rating") {
      ForEach(0...10, id: \.self) { rating in
        Button(rating == 0 ? "Clear rating" : "\(Double(rating)/2, specifier: "%.1f") stars") {
          session.perform(
            "catalogue.set_rating",
            ["hash": item.raw["rating_hash"], "album": .bool(album), "rating": .int(rating)])
        }
      }
    }.disabled(item.raw["rating_hash"].stringValue.isEmpty)
  }
}
struct TrackRow: View {
  let title: String
  var artist = ""
  var number = 0
  var duration: Int64 = 0
  var active = false
  var body: some View {
    HStack(spacing: 12) {
      if active {
        Image(systemName: "waveform").foregroundStyle(.tint).frame(width: 24)
      } else if number > 0 {
        Text("\(number)").monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(
          width: 24)
      }
      VStack(alignment: .leading, spacing: 4) {
        // The one playing stands out from the rest of the list.
        Text(title).lineLimit(1).fontWeight(active ? .semibold : nil)
          .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        if !artist.isEmpty { Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if duration > 0 {
        Text(time(Double(duration) / 1000)).font(.caption.monospacedDigit()).foregroundStyle(
          .secondary)
      }
    }.padding(.vertical, 5).contentShape(Rectangle())
  }
}
func time(_ seconds: Double) -> String {
  guard seconds.isFinite else { return "0:00" }
  let total = max(0, Int(seconds))
  return "\(total/60):\(String(format: "%02d", total%60))"
}

struct EngineListsView: View {
  @Environment(AppModel.self) private var model
  let session: EngineSession
  var body: some View {
    List {
      ForEach(session.lists, id: \.identity) { list in
        NavigationLink {
          SavedListView(session: session, list: list)
        } label: {
          Label(
            list["name"].stringValue,
            systemImage: list["saved"].boolValue ? "music.note.list" : "list.bullet.rectangle")
        }
      }
    }.task { try? await session.refreshLists() }.refreshable { try? await session.refreshLists() }
  }
}
struct SavedListView: View {
  @Environment(AppModel.self) private var model
  let session: EngineSession
  let list: JSON
  @State private var entries: [JSON] = []
  var body: some View {
    List {
      Button("Play list", systemImage: "play.fill") {
        session.perform("list.play", ["id": list["id"]])
      }
      ForEach(entries, id: \.identity) { item in
        Button {
          session.perform("list.play", ["id": list["id"], "entry": item["entry"]])
        } label: {
          TrackRow(
            title: item["title"].stringValue, artist: item["artist"].stringValue,
            duration: item["duration_ms"].intValue
          ).foregroundStyle(.primary)
        }
      }
    }.navigationTitle(list["name"].stringValue)
      .task {
        do {
          entries = try await session.control.call("list.get", ["id": list["id"]])["items"]
            .arrayValue
        } catch { model.problem = error.localizedDescription }
      }
  }
}
