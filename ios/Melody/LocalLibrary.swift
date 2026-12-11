// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import SwiftUI

/// This iPhone's downloads, browsed as an engine's library is: artists,
/// albums and the newest, every track playable without the server.
struct LocalLibrary: View {
  @Environment(AppModel.self) private var model
  /// 0 artists, 1 albums, 2 recent -- as the Library tab's picker.
  let selection: Int
  @State private var added: [String: Date] = [:]
  var body: some View {
    let albums = model.downloads.albums.filter { $0.tracks.contains(where: \.ready) }
    List {
      switch selection {
      case 0:
        ForEach(Self.artists(albums), id: \.self) { artist in
          NavigationLink {
            List(Self.sorted(albums.filter { $0.album.artist == artist })) { album in
              LocalAlbumRow(album: album)
            }.listStyle(.plain).navigationTitle(artist)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(artist.isEmpty ? "Unknown artist" : artist)
              let count = albums.filter { $0.album.artist == artist }.count
              Text("\(count) album\(count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      case 2:
        ForEach(albums.sorted { (added[$0.id] ?? .distantPast) > (added[$1.id] ?? .distantPast) }) { album in
          LocalAlbumRow(album: album)
        }
      case 3:
        RatingClashes()
        LocalPlaylists()
      default:
        ForEach(Self.sorted(albums)) { album in LocalAlbumRow(album: album) }
      }
    }
    .listStyle(.plain)
    .overlay {
      if albums.isEmpty {
        ContentUnavailableView(
          "Nothing on this iPhone yet", systemImage: "iphone",
          description: Text(
            "Keep albums offline from an engine's library, or collect them with Settings → Library export."))
      }
    }
    .task(id: albums.count) {
      var dates: [String: Date] = [:]
      for album in albums { dates[album.id] = await model.downloads.disk.added(album.id) }
      added = dates
    }
  }

  static func artists(_ albums: [KeptAlbum]) -> [String] {
    Array(Set(albums.map(\.album.artist))).sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
  }
  static func sorted(_ albums: [KeptAlbum]) -> [KeptAlbum] {
    albums.sorted {
      ($0.album.artist.lowercased(), $0.album.year, $0.album.title.lowercased())
        < ($1.album.artist.lowercased(), $1.album.year, $1.album.title.lowercased())
    }
  }
}

struct LocalAlbumRow: View {
  let album: KeptAlbum
  var body: some View {
    NavigationLink {
      OfflineAlbumView(album: album)
    } label: {
      HStack(spacing: 12) {
        LocalCover(album: album).frame(width: 54, height: 54)
        VStack(alignment: .leading, spacing: 3) {
          Text(album.album.title).lineLimit(2)
          let ready = album.tracks.filter(\.ready).count
          Text(
            [album.album.artist, album.album.year, "\(ready) track\(ready == 1 ? "" : "s")"]
              .filter { !$0.isEmpty }.joined(separator: " · ")
          ).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
    }
  }
}

/// A downloaded album's own cover, from its offline folder.
struct LocalCover: View {
  @Environment(AppModel.self) private var model
  let album: KeptAlbum
  @State private var image: UIImage?
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 6).fill(.quaternary)
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "music.note").foregroundStyle(.secondary)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .task(id: album.id) {
      if let data = await model.downloads.cover(album) { image = UIImage(data: data) }
    }
  }
}

/// Search among the downloads: albums and tracks whose title, artist or year
/// match every word typed.
struct LocalSearchResults: View {
  @Environment(AppModel.self) private var model
  let text: String
  var body: some View {
    let words = text.lowercased().split(separator: " ").map(String.init)
    let albums = model.downloads.albums.filter { $0.tracks.contains(where: \.ready) }
    let matches = { (fields: [String]) in
      let haystack = fields.joined(separator: " ").lowercased()
      return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
    }
    let foundAlbums = LocalLibrary.sorted(albums.filter {
      matches([$0.album.title, $0.album.artist, $0.album.year])
    })
    let foundTracks = albums.flatMap { album in
      album.tracks.enumerated().compactMap { index, track in
        track.ready && matches([track.item.title, track.item.artist, track.item.album, album.album.year])
          ? (album, index, track) : nil
      }
    }.prefix(200)
    if !foundAlbums.isEmpty {
      Section("Albums on this iPhone") {
        ForEach(foundAlbums) { album in LocalAlbumRow(album: album) }
      }
    }
    if !foundTracks.isEmpty {
      Section("Tracks on this iPhone") {
        ForEach(Array(foundTracks), id: \.2.id) { album, index, track in
          Button {
            model.playOffline(album, index: index)
          } label: {
            TrackRow(title: track.item.title, artist: track.item.artist, duration: track.item.duration)
              .foregroundStyle(.primary)
          }
          .contextMenu { LocalRatingMenu(item: LocalItem(album: album.id, index: index)) }
        }
      }
    }
    if !words.isEmpty && foundAlbums.isEmpty && foundTracks.isEmpty {
      Text("Nothing on this iPhone matches “\(text)”.").foregroundStyle(.secondary)
    }
  }
}

/// The engine's dynamic playlists, played from what is on this iPhone.
struct LocalPlaylists: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let items = model.localItems
    Section {
      if model.rules.isEmpty {
        Text("Connect to your engine once to bring its playlists here.").foregroundStyle(.secondary)
      }
      ForEach(model.rules) { rule in
        let outcome = Self.outcome(rule, items: items)
        Button {
          model.playRule(rule)
        } label: {
          HStack {
            Image(systemName: rule.shuffle ? "shuffle" : "list.bullet").foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
              Text(rule.name).foregroundStyle(.primary)
              Text(outcome.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
          }
        }
        .disabled(!outcome.playable)
        .accessibilityIdentifier("local-playlist-" + rule.name)
      }
    } header: {
      Text("Playlists from your engine")
    } footer: {
      VStack(alignment: .leading, spacing: 6) {
        Text(
          "Played from the music on this iPhone, as the engine plays them from its library. Ratings: "
            + (model.ratingsUpdated.map { "synced " + $0.formatted(.relative(presentation: .named)) } ?? "not yet synced")
            + (model.pendingRatings.isEmpty ? "." : "; \(model.pendingRatings.count) set here, waiting to reach your engine."))
        if model.sessions.contains(where: \.connected) {
          Button(model.updatingRatings ? "Syncing ratings…" : "Sync ratings now") {
            Task {
              await model.refreshRules()
              await model.syncRatings(force: true)
            }
          }.disabled(model.updatingRatings)
        }
      }
    }
    .task {
      await model.refreshRules()
      await model.syncRatings()
    }
  }

  static func outcome(_ rule: DynamicRule, items: [(LocalItem, LocalTrackFacts)]) -> (playable: Bool, detail: String) {
    do {
      let query = try LocalQuery.parse(rule.query)
      let count = items.filter { query.matches($0.1) }.count
      let plays = rule.limit > 0 ? min(rule.limit, count) : count
      if count == 0 { return (false, "No track on this iPhone matches \(rule.query)") }
      return (true, "\(count) on this iPhone match · plays \(plays)" + (rule.shuffle ? ", shuffled" : ""))
    } catch {
      return (false, error.localizedDescription)
    }
  }
}

/// The engine stores ratings in half-star steps on a 0–10 scale.
struct TrackRatingStars: View {
  let rating: Int

  var body: some View {
    let value = min(10, max(0, rating))
    HStack(spacing: 4) {
      ForEach(0..<5) { index in
        let remaining = value - index * 2
        Image(systemName: remaining >= 2 ? "star.fill" : remaining == 1 ? "star.leadinghalf.filled" : "star")
          .foregroundStyle(remaining > 0 ? Color.yellow : Color.secondary)
      }
    }
    .font(.subheadline)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(value == 0 ? Text("Unrated") : Text("\(Double(value) / 2, specifier: "%.1f") out of 5 stars"))
    .accessibilityIdentifier("now-playing-track-rating")
  }
}

/// Rating a downloaded track: here at once, on its engine at the next sync.
struct LocalRatingMenu: View {
  @Environment(AppModel.self) private var model
  let item: LocalItem
  var showsStars = false
  var body: some View {
    let current = Int(model.track(item)?.item.raw["rating"].intValue ?? 0)
    Menu {
      ForEach(0...10, id: \.self) { rating in
        Button {
          model.rate(item, rating)
        } label: {
          if rating == current {
            Label(rating == 0 ? "No rating" : "\(Double(rating) / 2, specifier: "%.1f") stars", systemImage: "checkmark")
          } else {
            Text(rating == 0 ? "Clear rating" : "\(Double(rating) / 2, specifier: "%.1f") stars")
          }
        }
      }
    } label: {
      if showsStars {
        TrackRatingStars(rating: current)
      } else {
        Label(current == 0 ? "Rate" : "\(Double(current) / 2, specifier: "%.1f") stars", systemImage: current == 0 ? "star" : "star.fill")
      }
    }
  }
}

/// Ratings set here and elsewhere since: the engine's stands until chosen.
struct RatingClashes: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    if !model.ratingClashes.isEmpty {
      Section {
        ForEach(model.ratingClashes) { clash in
          VStack(alignment: .leading, spacing: 6) {
            Text(clash.change.title)
            Text("Rated \(stars(clash.change.rating)) here, \(stars(clash.server)) on your engine since")
              .font(.caption).foregroundStyle(.secondary)
            HStack {
              Button("Keep mine") { model.resolveClash(clash, keepMine: true) }
              Spacer()
              Button("Keep the engine's") { model.resolveClash(clash, keepMine: false) }
            }.buttonStyle(.borderless).font(.callout)
          }
        }
      } header: {
        Text("Rated in two places")
      }
    }
  }
  func stars(_ rating: Int) -> String { rating == 0 ? "no stars" : String(format: "%.1f stars", Double(rating) / 2) }
}

/// This iPhone's own queue -- never the server's.
struct LocalQueueView: View {
  @Environment(AppModel.self) private var model
  @State private var clear = false
  private var playingPosition: Int? { model.offline ? model.localPosition : nil }
  var body: some View {
    ScrollViewReader { proxy in
    List {
      if !model.localQueue.isEmpty {
        Section(model.localQueueName.isEmpty ? "On this iPhone" : model.localQueueName + " · on this iPhone") {
          ForEach(Array(model.localQueue.enumerated()), id: \.offset) { position, item in
            if let track = model.track(item) {
              Button {
                model.playLocal(at: position)
              } label: {
                TrackRow(
                  title: track.item.title, artist: track.item.artist, number: position + 1,
                  duration: track.item.duration, active: position == playingPosition)
              }.foregroundStyle(.primary)
              .listRowBackground(position == playingPosition ? Color.accentColor.opacity(0.14) : nil)
              .contextMenu { LocalRatingMenu(item: item) }
            }
          }.onDelete { model.removeFromLocalQueue(at: $0) }
        }
      }
    }
    .listStyle(.plain)
    // The track playing is always in view: on opening, and as it changes.
    .onAppear { if let playing = playingPosition { proxy.scrollTo(playing, anchor: .center) } }
    .onChange(of: playingPosition) { _, playing in
      guard let playing else { return }
      withAnimation { proxy.scrollTo(playing, anchor: .center) }
    }
    }
    .overlay {
      if model.localQueue.isEmpty {
        ContentUnavailableView(
          "Nothing queued on this iPhone", systemImage: "iphone",
          description: Text("Play an album or a playlist from Library. The server's queue is not shown here."))
      }
    }
    .toolbar {
      if !model.localQueue.isEmpty {
        ToolbarItemGroup(placement: .bottomBar) {
          EditButton()
          Spacer()
          Button("Clear queue", systemImage: "trash", role: .destructive) { clear = true }
        }
      }
    }
    .confirmationDialog("Clear this iPhone's queue?", isPresented: $clear, titleVisibility: .visible) {
      Button("Clear queue", role: .destructive) { model.clearLocalQueue() }
    }
  }
}
