// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MelodyCore
import Network
import Observation
import Security

enum Passwords {
  private static func query(_ id: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.zeltak.melody.ios", kSecAttrAccount as String: id,
    ]
  }
  static func read(_ id: String) -> String {
    var query = query(id)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  static func save(_ value: String, id: String) throws {
    let item = query(id)
    let data = Data(value.utf8)
    let status = SecItemUpdate(
      item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var new = item
      new[kSecValueData as String] = data
      new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else {
        throw MelodyError("Could not save the password in Keychain.")
      }
    } else if status != errSecSuccess {
      throw MelodyError("Could not update the password in Keychain.")
    }
  }
  static func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

struct NearbyEngine: Identifiable {
  var id: String
  var name: String
  var address: String
}
@MainActor @Observable final class Discovery {
  var engines: [NearbyEngine] = []
  var metered = false
  private var browser: NWBrowser?
  private let monitor = NWPathMonitor()
  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor in self?.metered = path.isExpensive || path.isConstrained }
    }
    monitor.start(queue: DispatchQueue(label: "melody.network"))
    let browser = NWBrowser(for: .bonjour(type: "_melody._tcp", domain: nil), using: .tcp)
    self.browser = browser
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor in
        self?.engines = results.compactMap { result in
          guard case .service(let name, let type, let domain, _) = result.endpoint else {
            return nil
          }
          // DNS-SD service endpoints are resolved through NetService below.
          return NearbyEngine(id: "\(name).\(type).\(domain)", name: name, address: "")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      }
    }
    browser.start(queue: DispatchQueue(label: "melody.discovery"))
  }
}

@MainActor final class ServiceResolver: NSObject, @preconcurrency NetServiceDelegate {
  private var services: [NetService] = []
  private var completions: [ObjectIdentifier: (String) -> Void] = [:]
  func resolve(name: String, completion: @escaping (String) -> Void) {
    let service = NetService(domain: "local.", type: "_melody._tcp.", name: name)
    services.append(service)
    completions[ObjectIdentifier(service)] = completion
    service.delegate = self
    service.resolve(withTimeout: 5)
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    let completion = completions.removeValue(forKey: ObjectIdentifier(sender))
    if let host = sender.hostName { completion?("\(host):\(sender.port)") }
    services.removeAll { $0 === sender }
    sender.stop()
  }
  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    completions.removeValue(forKey: ObjectIdentifier(sender))
    services.removeAll { $0 === sender }
    sender.stop()
  }
}
