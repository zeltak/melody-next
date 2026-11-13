// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MelodyCore

let address = ProcessInfo.processInfo.environment["MELODY_SERVER"] ?? "192.168.1.111:6603"
let password = ProcessInfo.processInfo.environment["MELODY_PASSWORD"] ?? ""
let client = EngineTransport()
do {
  try await client.open(Endpoint(address), password: password)
  let info = try await client.call("engine.info")
  print("Connected to \(info["name"].stringValue), protocol level \(info["level"].intValue)")
  let state = try await client.call("playback.state")
  let albums = try await client.call(
    "catalogue.query", ["kind": 1, "limit": 3, "newest_first": true])
  let outputs = try await client.call("outputs.list")
  print(
    "Playback: \(state["status"].stringValue); recent albums: \(albums["entries"].arrayValue.count); outputs: \(outputs["outputs"].arrayValue.count)"
  )
  if ProcessInfo.processInfo.environment["MELODY_VERIFY_DOWNLOAD"] == "1",
    let album = albums["entries"].arrayValue.first {
    let tracks = try await client.call("catalogue.query", ["kind": 2, "album_key": album["key"], "limit": 1])
    if let track = tracks["entries"].arrayValue.first {
      let ticket = try await client.call("streams.ticket", ["path": track["key"], "format": "opus", "bitrate": 128])
      let url = try Endpoint(address).streamURL(port: Int(ticket["port"].intValue), query: ticket["query"].stringValue)
      let (input, response) = try await URLSession.shared.download(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MelodyError("The ticketed download failed.") }
      let output = input.appendingPathExtension("wav")
      defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
      try OggOpus.decode(input: input, output: output)
      let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
      print("Ticketed Opus download decoded successfully; PCM bytes: \(attributes[.size] ?? 0)")
    }
  }
  await client.disconnect()
} catch {
  print("Connection failed: \(error.localizedDescription)")
  await client.disconnect()
  exit(1)
}
