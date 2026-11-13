// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import Network

public actor EngineTransport {
  public nonisolated let messages: AsyncStream<JSON>
  private let events: AsyncStream<JSON>.Continuation
  private var connection: NWConnection?
  private var websocket: URLSessionWebSocketTask?
  private var reader: Task<Void, Never>?
  private var opening: CheckedContinuation<Void, Error>?
  private var pending: [Int64: CheckedContinuation<JSON, Error>] = [:]
  private var deadlines: [Int64: Task<Void, Never>] = [:]
  private var nextID: Int64 = 0
  private var generation = 0
  public init() {
    let stream = AsyncStream<JSON>.makeStream(bufferingPolicy: .bufferingNewest(512))
    messages = stream.stream
    events = stream.continuation
  }
  public func open(_ endpoint: Endpoint, password: String) async throws {
    disconnect()
    generation += 1
    let version = generation
    if let url = endpoint.websocketURL {
      let task = URLSession.shared.webSocketTask(with: url)
      websocket = task
      task.maximumMessageSize = 64 * 1024 * 1024
      task.resume()
      reader = Task { [weak self] in
        do {
          while !Task.isCancelled {
            let frame = try await task.receive()
            let data: Data
            switch frame {
            case .data(let value): data = value
            case .string(let value): data = Data(value.utf8)
            @unknown default: continue
            }
            await self?.webFrame(data, generation: version)
          }
        } catch { await self?.failed(error, generation: version) }
      }
    } else {
      let channel = NWConnection(
        host: NWEndpoint.Host(endpoint.host),
        port: NWEndpoint.Port(rawValue: UInt16(endpoint.port))!, using: .tcp)
      connection = channel
      try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
        opening = waiter
        channel.stateUpdateHandler = { [weak self] state in
          Task { await self?.stateChanged(state, generation: version) }
        }
        channel.start(queue: DispatchQueue(label: "org.melody.ios.transport"))
        Task {
          try? await Task.sleep(for: .seconds(10))
          await self.openTimedOut(version)
        }
      }
      reader = Task { [weak self] in
        var framer = LineFramer()
        do {
          while !Task.isCancelled {
            let data = try await Self.receive(channel)
            if data.isEmpty { throw MelodyError("The engine closed the connection.") }
            for line in try framer.append(data) {
              await self?.dispatch(try JSON.parse(line), generation: version)
            }
          }
        } catch { await self?.failed(error, generation: version) }
      }
    }
    do {
      let answer = try await call("session.authenticate", ["password": .string(password)])
      guard answer["authenticated"].boolValue else {
        throw MelodyError("The Melody password was refused.", code: "unauthorized")
      }
    } catch {
      if version == generation { disconnect() }
      throw error
    }
  }
  private func stateChanged(_ state: NWConnection.State, generation version: Int) {
    guard version == generation else { return }
    switch state {
    case .ready:
      opening?.resume()
      opening = nil
    case .failed(let error): failed(error, generation: version)
    case .cancelled: failed(MelodyError("Connection cancelled."), generation: version)
    default: break
    }
  }
  private func openTimedOut(_ version: Int) {
    if version == generation && opening != nil {
      failed(MelodyError("Connection timed out."), generation: version)
    }
  }
  private nonisolated static func receive(_ connection: NWConnection) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
        data, _, complete, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: data ?? Data())
        }
      }
    }
  }
  private func webFrame(_ data: Data, generation: Int) {
    do {
      for line in data.split(separator: 10) where !line.isEmpty {
        dispatch(try JSON.parse(Data(line)), generation: generation)
      }
    } catch { failed(error, generation: generation) }
  }
  private func dispatch(_ message: JSON, generation version: Int) {
    guard version == generation else { return }
    if !message["method"].isNull || !message["event"].isNull {
      events.yield(message)
      return
    }
    let id = message["id"].intValue
    guard let waiter = pending.removeValue(forKey: id) else { return }
    deadlines.removeValue(forKey: id)?.cancel()
    if !message["error"].isNull {
      waiter.resume(
        throwing: MelodyError(
          message["error"]["message"].stringValue, code: message["error"]["code"].stringValue))
    } else {
      waiter.resume(returning: message["result"])
    }
  }
  public func call(_ method: String, _ params: JSON = [:], timeout: Double = 15) async throws
    -> JSON
  {
    guard connection != nil || websocket != nil else {
      throw MelodyError("Not connected to Melody.")
    }
    guard pending.count < 64 else { throw MelodyError("Too many pending requests.") }
    nextID += 1
    let id = nextID
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { waiter in
        pending[id] = waiter
        deadlines[id] = Task {
          try? await Task.sleep(for: .seconds(timeout))
          if !Task.isCancelled { self.expire(id) }
        }
        Task {
          do {
            try await self.send(["id": .integer(id), "method": .string(method), "params": params])
          } catch { self.expire(id, error: error) }
        }
      }
    } onCancel: {
      Task { await self.expire(id, error: CancellationError()) }
    }
  }
  public func send(_ message: JSON) async throws {
    let data = try message.data()
    if let websocket {
      try await websocket.send(.string(String(decoding: data, as: UTF8.self)))
    } else if let connection {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        connection.send(
          content: data + Data([10]),
          completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          })
      }
    } else {
      throw MelodyError("Not connected to Melody.")
    }
  }
  private func expire(_ id: Int64, error: Error = MelodyError("The engine did not answer.")) {
    deadlines.removeValue(forKey: id)?.cancel()
    pending.removeValue(forKey: id)?.resume(throwing: error)
  }
  private func failed(_ error: Error, generation version: Int) {
    guard version == generation else { return }
    disconnect()
    events.yield([
      "event": "disconnected", "data": ["message": .string(error.localizedDescription)],
    ])
  }
  public func invalidate() {
    failed(MelodyError("The connection was lost."), generation: generation)
  }
  public func disconnect() {
    generation += 1
    reader?.cancel()
    reader = nil
    connection?.cancel()
    connection = nil
    websocket?.cancel(with: .goingAway, reason: nil)
    websocket = nil
    opening?.resume(throwing: MelodyError("Connection closed."))
    opening = nil
    for (_, task) in deadlines { task.cancel() }
    deadlines.removeAll()
    for (_, waiter) in pending { waiter.resume(throwing: MelodyError("Connection closed.")) }
    pending.removeAll()
  }
}
