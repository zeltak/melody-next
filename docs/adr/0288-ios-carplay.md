# ADR-0288: An offline-first CarPlay audio interface

Status: Accepted for initial implementation, 2026-11-12. CarPlay display,
vehicle routes and entitlement provisioning remain unqualified.

## Decision

- **Trackknife decision:** CarPlay uses Apple's audio templates. The first
  interface browses downloaded albums, their tracks, and the system Now Playing
  template. Album lists omit downloads without any complete tracks; unfinished
  tracks are disabled. Lists page within platform limits without losing the
  original album track indices. Changes to downloads and playback refresh the
  visible lists through observation, without a polling timer.
- **Trackknife decision:** reuse `AppModel` and the existing phone player,
  offline files, metadata and remote commands. An awaited offline-start service
  lets the selected row finish its loading indicator after preparation, or show
  an error. Missing files fail before replacing the current offline selection.
  Pending selections are cancelled when CarPlay disconnects; decoding must
  observe cancellation before starting sound. Connection itself does not issue
  a play command. The normal audio session routes phone audio to the car.
- **Trackknife decision:** the CarPlay Now Playing button shows only the phone's
  actual audio. It does not select a home engine's speakers or silently change
  its queue/output. Playback already streamed to the iPhone can use Now Playing;
  selecting an online library item directly from CarPlay is a **Proposal** for
  a later increment. Offline downloads are the initial browsing scope because
  they remain available away from the home engine.
- **Trackknife decision:** the `Melody CarPlay` scheme uses a dedicated `CarPlay`
  configuration and `com.apple.developer.carplay-audio` entitlement. It does not
  require an App Group or include the Home Screen widget. `NO_APP_GROUP`
  describes that storage choice for both this configuration and Personal;
  player behavior is implemented once. Personal builds remain signable without
  the CarPlay entitlement and do not advertise a CarPlay app icon.

## Apple's signing requirements

A real CarPlay application requires an appropriate provisioned audio entitlement.
An active Apple Developer Program membership alone does not grant this managed
capability: Apple must approve a separate request, then the App ID and signing
profile must include it. The CarPlay Simulator also requires the app's CarPlay
entitlement. A successful build or unit test is not a CarPlay display or vehicle
test. See [Apple's entitlement instructions](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements)
and [simulator requirements](https://developer.apple.com/documentation/carplay/using-the-carplay-simulator).

Apple also exposes metadata and transport from a phone audio app through
CarPlay's system Now Playing, independent of an app-specific browser icon
([Apple's explanation](https://developer.apple.com/videos/play/wwdc2017/719/)).
The existing MediaPlayer integration provides that metadata and transport;
physical-car behavior is still an **Unknown** until tested.

## Validation and remaining work

Hosted tests cover partial downloads, deterministic ordering, paging without
dropped or duplicated rows, correct scene delegate selectors, and failed
selection preserving playback. iPhone UI tests cover continued startup and
navigation with the CarPlay scene manifest present. **Unknown:** CarPlay template
presentation, locked-phone access to offline files and Keychain, vehicle audio
interruptions, steering-wheel controls and wired/wireless disconnects until
qualified on an entitled simulator build and real hardware. Search, online
browsing and Siri library intents remain **Proposals**, not implemented claims.
