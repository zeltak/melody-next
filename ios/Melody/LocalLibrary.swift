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
      if let data = await model.downloads.disk.coverData(album.id) { image = UIImage(data: data) }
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
            + (model.ratingsUpdated.map { "updated " + $0.formatted(.relative(presentation: .named)) } ?? "not yet updated")
            + ".")
        if model.sessions.contains(where: \.connected) {
          Button(model.updatingRatings ? "Updating ratings…" : "Update ratings now") {
            Task {
              await model.refreshRules()
              await model.refreshRatings()
            }
          }.disabled(model.updatingRatings)
        }
      }
    }
    .task {
      await model.refreshRules()
      if model.ratingsUpdated.map({ $0 < Date().addingTimeInterval(-6 * 3600) }) ?? true {
        await model.refreshRatings()
      }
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

/// This iPhone's own queue -- never the server's.
struct LocalQueueView: View {
  @Environment(AppModel.self) private var model
  @State private var clear = false
  var body: some View {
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
                  duration: track.item.duration, active: position == model.localPosition && model.offline)
              }.foregroundStyle(.primary)
            }
          }.onDelete { model.removeFromLocalQueue(at: $0) }
        }
      }
    }
    .listStyle(.plain)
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
