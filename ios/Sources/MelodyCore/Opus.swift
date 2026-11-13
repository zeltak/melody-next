import COpus
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum OggOpus {
  /// Decode one Ogg Opus logical stream to bounded-memory, sample-trimmed PCM.
  /// The BSD-licensed reference decoder is used because AVPlayer does not read Ogg.
  public static func decode(input: URL, output: URL) throws {
    let source = try FileHandle(forReadingFrom: input)
    defer { try? source.close() }
    FileManager.default.createFile(atPath: output.path, contents: Data(repeating: 0, count: 44))
    let destination = try FileHandle(forWritingTo: output)
    defer { try? destination.close() }
    try destination.seek(toOffset: 44)
    var decoder: OpaquePointer?
    defer { if let decoder { opus_decoder_destroy(decoder) } }
    var packet = Data()
    var channels: Int32 = 0
    var skip = 0
    var written: Int64 = 0
    var lastGranule: Int64 = -1
    var preSkip = 0
    var headerGain: Float = 1
    var serial: UInt32?
    var sequence: UInt32 = 0
    var tags = false
    var ended = false
    func exact(_ count: Int) throws -> Data {
      let data = try source.read(upToCount: count) ?? Data()
      guard data.count == count else { throw MelodyError("Truncated Ogg stream.") }
      return data
    }
    while let header = try source.read(upToCount: 27), !header.isEmpty {
      try Task.checkCancellation()
      guard header.count == 27, String(decoding: header.prefix(4), as: UTF8.self) == "OggS",
        header[4] == 0, !ended
      else { throw MelodyError("Invalid or chained Ogg stream.") }
      let pageSerial = UInt32(little(header, 14, 4))
      let pageSequence = UInt32(little(header, 18, 4))
      if let serial {
        guard serial == pageSerial, pageSequence == sequence &+ 1 else {
          throw MelodyError("Ogg pages are missing or out of order.")
        }
      }
      serial = pageSerial
      sequence = pageSequence
      guard ((header[5] & 1) != 0) == !packet.isEmpty else {
        throw MelodyError("Invalid Ogg packet continuation.")
      }
      let lacing = try exact(Int(header[26]))
      let payload = try exact(lacing.reduce(0) { $0 + Int($1) })
      var page = header + lacing + payload
      let expected = UInt32(little(header, 22, 4))
      page.replaceSubrange(22..<26, with: [0, 0, 0, 0])
      guard checksum(page) == expected else {
        throw MelodyError("The Ogg download failed its checksum.")
      }
      let granule = little(header, 6, 8)
      if granule != UInt64.max { lastGranule = Int64(clamping: granule) }
      ended = header[5] & 4 != 0
      var offset = 0
      for size in lacing {
        packet.append(payload[offset..<(offset + Int(size))])
        offset += Int(size)
        // Audio packets are small; the metadata header is not: it carries the
        // cover (METADATA_BLOCK_PICTURE), often several hundred kilobytes.
        guard packet.count <= (tags ? 65536 : 16 << 20) else {
          throw MelodyError("Opus packet is too large.")
        }
        if size == 255 { continue }
        if decoder == nil {
          guard packet.count >= 19, packet.starts(with: Data("OpusHead".utf8)), packet[8] <= 15,
            [1, 2].contains(packet[9]), packet[18] == 0
          else { throw MelodyError("Only mono/stereo Opus streams are supported.") }
          channels = Int32(packet[9])
          preSkip = Int(little(packet, 10, 2))
          skip = preSkip
          let gain = Int16(bitPattern: UInt16(little(packet, 16, 2)))
          headerGain = pow(10, Float(gain) / (256 * 20))
          var error: Int32 = 0
          decoder = opus_decoder_create(48000, channels, &error)
          guard error == OPUS_OK, decoder != nil else {
            throw MelodyError("Could not create the Opus decoder.")
          }
        } else if !tags {
          guard packet.starts(with: Data("OpusTags".utf8)) else {
            throw MelodyError("Missing Opus metadata header.")
          }
          tags = true
        } else {
          guard let decoder else { throw MelodyError("Opus decoder is unavailable.") }
          var pcm = [Float](repeating: 0, count: 5760 * Int(channels))
          let frames = packet.withUnsafeBytes { bytes in
            opus_decode_float(
              decoder, bytes.bindMemory(to: UInt8.self).baseAddress, Int32(packet.count), &pcm,
              5760, 0)
          }
          guard frames >= 0 else { throw MelodyError("The Opus stream could not be decoded.") }
          let discard = min(skip, Int(frames))
          skip -= discard
          let samples = Array(pcm[(discard * Int(channels))..<(Int(frames) * Int(channels))]).map {
            $0 * headerGain
          }
          try samples.withUnsafeBytes { try destination.write(contentsOf: $0) }
          written += Int64(Int(frames) - discard)
        }
        packet.removeAll(keepingCapacity: true)
      }
    }
    guard decoder != nil, tags, ended, packet.isEmpty, lastGranule >= Int64(preSkip) else {
      throw MelodyError("The Opus download is incomplete.")
    }
    let frames = min(written, lastGranule - Int64(preSkip))
    let byteCount = frames * Int64(channels) * 4
    guard byteCount >= 0, byteCount < Int64(UInt32.max) - 36 else {
      throw MelodyError("Decoded track exceeds the WAV size limit.")
    }
    try destination.truncate(atOffset: UInt64(44 + byteCount))
    try destination.seek(toOffset: 0)
    var header = Data("RIFF".utf8)
    header.appendLE(UInt32(36 + byteCount))
    header.append(Data("WAVEfmt ".utf8))
    header.appendLE(UInt32(16))
    header.appendLE(UInt16(3))
    header.appendLE(UInt16(channels))
    header.appendLE(UInt32(48000))
    header.appendLE(UInt32(48000 * channels * 4))
    header.appendLE(UInt16(channels * 4))
    header.appendLE(UInt16(32))
    header.append(Data("data".utf8))
    header.appendLE(UInt32(byteCount))
    try destination.write(contentsOf: header)
  }
  public static func little(_ data: Data, _ offset: Int, _ bytes: Int) -> UInt64 {
    (0..<bytes).reduce(0) { $0 | UInt64(data[offset + $1]) << (8 * $1) }
  }
  public static func checksum(_ data: Data) -> UInt32 {
    data.reduce(UInt32(0)) { partial, byte in
      var crc = partial ^ UInt32(byte) << 24
      for _ in 0..<8 { crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04c1_1db7 : crc << 1 }
      return crc
    }
  }
}
extension Data {
  fileprivate mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
    var v = value.littleEndian
    Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
  }
}
