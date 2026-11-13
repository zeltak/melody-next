// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import SwiftUI

struct LyricsOverlay: View {
  @Environment(AppModel.self) private var model
  @State private var lyrics: TrackLyrics?
  @State private var loading = false
  @State private var message: String?
  private var key: String {
    if model.local { return "offline:" + (model.offlineTrack?.id ?? "") }
    return (model.followed?.id ?? "") + ":" + (model.followed?.state["path"].stringValue ?? "")
      + ":" + String(model.followed?.catalogueRevision ?? 0)
  }

  var body: some View {
    VStack(spacing: 10) {
      if loading {
        ProgressView("Reading lyrics…").frame(maxHeight: .infinity)
      } else if let lyrics, !lyrics.lines.isEmpty {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
          let active = lyrics.currentLine(at: model.position)
          ScrollViewReader { scroll in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(lyrics.lines.indices, id: \.self) { index in
                  Text(lyrics.lines[index].text.isEmpty ? " " : lyrics.lines[index].text)
                    .font(.title3.weight(active == index ? .bold : .medium))
                    .foregroundStyle(active == index || !lyrics.synced ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).id(index)
                }
              }.padding(22)
            }
            .onChange(of: active) { _, line in
              if let line { withAnimation { scroll.scrollTo(line, anchor: .center) } }
            }
          }
        }
        Text(lyrics.source.hasPrefix("tag:") ? "From embedded tags" : "From " + lyrics.source)
          .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
      } else {
        ContentUnavailableView("No lyrics", systemImage: "text.quote",
          description: Text(message ?? "This track has no embedded lyrics or lyrics sidecar."))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial)
    .task(id: key) {
      let requestKey = key
      lyrics = nil
      loading = false
      message = nil
      if model.local {
        // On this iPhone: from the playing file itself, as it was exported.
        guard let album = model.offlineAlbum, model.offline,
          album.tracks.indices.contains(model.offlineIndex),
          let file = await model.downloads.disk.existing(album.id, file: album.tracks[model.offlineIndex].file)
        else { return }
        loading = true
        let found = await Task.detached(priority: .userInitiated) { try? OpusMetadata.read(file).lyrics }.value
        if requestKey == key {
          loading = false
          lyrics = found
          if found == nil { message = "This track's file has no lyrics." }
        }
        return
      }
      guard let session = model.followed, !session.state["path"].stringValue.isEmpty else { return }
      loading = true
      defer { if requestKey == key { loading = false } }
      do {
        let response = try await session.control.call("catalogue.lyrics", ["path": session.state["path"]])
        try Task.checkCancellation()
        guard requestKey == key else { return }
        lyrics = try TrackLyrics(response: response)
      } catch is CancellationError {
      } catch {
        if !Task.isCancelled && requestKey == key { message = error.localizedDescription }
      }
    }
  }
}
