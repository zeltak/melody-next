import Network
// SPDX-License-Identifier: GPL-3.0-only
import XCTest

@testable import MelodyCore

actor FakeEngine {
  let listener: NWListener
  var ready: CheckedContinuation<Int, Error>?
  var sockets: [NWConnection] = []
  var readers: [Task<Void, Never>] = []
  init() throws { listener = try NWListener(using: .tcp, on: .any) }
  func start() async throws -> Int {
    try await withCheckedThrowingContinuation { continuation in
      ready = continuation
      listener.stateUpdateHandler = { state in Task { await self.changed(state) } }
      listener.newConnectionHandler = { socket in Task { await self.accept(socket) } }
      listener.start(queue: DispatchQueue(label: "melody.test.engine"))
    }
  }
  private func changed(_ state: NWListener.State) {
    if case .ready = state {
      ready?.resume(returning: Int(listener.port!.rawValue))
      ready = nil
    }
    if case .failed(let error) = state {
      ready?.resume(throwing: error)
      ready = nil
    }
  }
  private func accept(_ socket: NWConnection) {
    sockets.append(socket)
    socket.start(queue: DispatchQueue(label: "melody.test.peer"))
    readers.append(
      Task {
        var framer = LineFramer()
        do {
          while !Task.isCancelled {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
              socket.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
                data, _, _, error in
                if let error {
                  continuation.resume(throwing: error)
                } else {
                  continuation.resume(returning: data ?? Data())
                }
              }
            }
            if data.isEmpty { break }
            for line in try framer.append(data) {
              try await answer(JSON.parse(line), socket: socket)
            }
          }
        } catch {}
      })
  }
  private func answer(_ request: JSON, socket: NWConnection) async throws {
    let method = request["method"].stringValue
    if method == "hang" { return }
    if method == "drop" {
      socket.cancel()
      return
    }
    var answer: JSON = ["id": request["id"], "result": ["method": .string(method)]]
    if method == "session.authenticate" {
      answer["result"] = ["authenticated": true]
      if request["params"]["password"].stringValue != "correct" {
        answer = [
          "id": request["id"], "error": ["code": "unauthorized", "message": "Wrong password"],
        ]
      }
    }
    let event: JSON = ["event": "test.changed", "data": ["title": "שלום 🎵"]]
    let payload = try event.data() + Data([10]) + answer.data() + Data([10])
    socket.send(content: payload, completion: .contentProcessed { _ in })
  }
  func stop() {
    for reader in readers { reader.cancel() }
    for socket in sockets { socket.cancel() }
    listener.cancel()
  }
}
final class TransportTests: XCTestCase {
  func testAuthenticationMultiplexingEventsTimeoutAndDisconnect() async throws {
    let engine = try FakeEngine()
    let port = try await engine.start()
    let endpoint = try Endpoint("127.0.0.1:\(port)")
    let client = EngineTransport()
    do {
      try await client.open(endpoint, password: "correct")
      async let first = client.call("first")
      async let second = client.call("second")
      let result = try await (first, second)
      XCTAssertEqual(result.0["method"].stringValue, "first")
      XCTAssertEqual(result.1["method"].stringValue, "second")
      do {
        _ = try await client.call("hang", timeout: 0.03)
        XCTFail("A silent request must time out")
      } catch {}
      do {
        _ = try await client.call("drop", timeout: 1)
        XCTFail("A disconnect must reject pending requests")
      } catch {}
      do {
        try await client.open(endpoint, password: "wrong")
        XCTFail("Wrong password was accepted")
      } catch let error as MelodyError { XCTAssertEqual(error.code, "unauthorized") }
    } catch {
      await client.disconnect()
      await engine.stop()
      throw error
    }
    await client.disconnect()
    await engine.stop()
  }
}
