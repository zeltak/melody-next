// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What an Ogg Opus file says of itself in its metadata header (OpusTags,
/// RFC 7845): its Vorbis comments, the cover embedded as a FLAC picture
/// block, and lyrics. Files the library export sends carry their source's
/// tags, cover and lyrics, so the phone can show them away from the engine.
public struct OpusMetadata: Sendable {
  /// Comments by upper-case name, each with its values in order.
  public let comments: [String: [String]]

  /// Reads only as far as the metadata header -- not the audio.
  public static func read(_ url: URL) throws -> OpusMetadata {
    let source = try FileHandle(forReadingFrom: url)
    defer { try? source.close() }
    var packet = Data()
    var packets = 0
    while let header = try source.read(upToCount: 27), header.count == 27 {
      guard String(decoding: header.prefix(4), as: UTF8.self) == "OggS" else {
        throw MelodyError("Not an Ogg file.")
      }
      let lacing = try source.read(upToCount: Int(header[26])) ?? Data()
      let payload = try source.read(upToCount: lacing.reduce(0) { $0 + Int($1) }) ?? Data()
      var offset = 0
      for size in lacing {
        packet.append(payload[offset..<(offset + Int(size))])
        offset += Int(size)
        guard packet.count <= 16 << 20 else { throw MelodyError("The metadata header is too large.") }
        if size == 255 { continue }
        packets += 1
        if packets == 2 { return try parse(packet) }
        packet.removeAll(keepingCapacity: true)
      }
    }
    throw MelodyError("The file has no metadata header.")
  }

  static func parse(_ packet: Data) throws -> OpusMetadata {
    guard packet.starts(with: Data("OpusTags".utf8)) else { throw MelodyError("Missing Opus metadata header.") }
    var position = 8
    func length() throws -> Int {
      guard position + 4 <= packet.count else { throw MelodyError("Truncated Opus metadata.") }
      defer { position += 4 }
      return Int(OggOpus.little(packet, position, 4))
    }
    let vendor = try length()
    position += vendor
    var comments: [String: [String]] = [:]
    for _ in 0..<(try length()) {
      let size = try length()
      guard position + size <= packet.count else { throw MelodyError("Truncated Opus metadata.") }
      let text = String(decoding: packet[(packet.startIndex + position)..<(packet.startIndex + position + size)], as: UTF8.self)
      position += size
      guard let equals = text.firstIndex(of: "=") else { continue }
      comments[text[..<equals].uppercased(), default: []].append(String(text[text.index(after: equals)...]))
    }
    return OpusMetadata(comments: comments)
  }

  /// The embedded cover: the front cover if there is one, else the first.
  public var picture: Data? {
    let blocks = (comments["METADATA_BLOCK_PICTURE"] ?? []).compactMap { Data(base64Encoded: $0) }
    let pictures = blocks.compactMap(Self.picture(block:))
    return (pictures.first { $0.type == 3 } ?? pictures.first)?.data
  }

  /// A FLAC picture block: type, MIME type, description, size and colours,
  /// then the image (all lengths big-endian).
  static func picture(block: Data) -> (type: UInt32, data: Data)? {
    var position = block.startIndex
    func number() -> UInt32? {
      guard position + 4 <= block.endIndex else { return nil }
      defer { position += 4 }
      return block[position..<(position + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }
    guard let type = number(), let mime = number(), position + Int(mime) <= block.endIndex else { return nil }
    position += Int(mime)
    guard let description = number(), position + Int(description) <= block.endIndex else { return nil }
    position += Int(description) + 16  // width, height, depth, colours
    guard let size = number(), size > 0, position + Int(size) <= block.endIndex else { return nil }
    return (type, block[position..<(position + Int(size))])
  }

  /// Lyrics the file carries: timed (LRC) when it has them, else plain text.
  public var lyrics: TrackLyrics? {
    for name in ["SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS"] {
      if let text = comments[name]?.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
        return TrackLyrics(text: text, source: "tag:" + name.lowercased())
      }
    }
    return nil
  }
}

extension TrackLyrics {
  /// Lyrics from a tag's text: lines timed `[mm:ss.xx]` are synced; without
  /// a time the text is shown as it is.
  public init(text: String, source: String) {
    var timed: [Line] = []
    var plain: [Line] = []
    for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
      var line = Substring(raw)
      var times: [Int64] = []
      while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
        let stamp = line[line.index(after: line.startIndex)..<close]
        let parts = stamp.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { break }
        times.append(Int64((minutes * 60 + seconds) * 1000))
        line = line[line.index(after: close)...]
      }
      let words = line.trimmingCharacters(in: .whitespaces)
      if times.isEmpty {
        plain.append(Line(text: words, time_ms: nil))
      } else {
        timed += times.map { Line(text: words, time_ms: $0) }
      }
    }
    if timed.isEmpty {
      self.init(source: source, synced: false, lines: plain)
    } else {
      self.init(source: source, synced: true, lines: timed.sorted { ($0.time_ms ?? 0) < ($1.time_ms ?? 0) })
    }
  }
}
