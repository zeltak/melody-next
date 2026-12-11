# ADR-0288: An offline-first CarPlay audio interface

Status: Accepted. Apple provisioned CarPlay Audio and Siri for the signed
build 23 archive. Vehicle routes and Siri recognition still need physical
qualification.

## Decision

- **Trackknife decision:** CarPlay opens a local-only library with Playlists,
  Artists, Albums and Tracks. Playlists are Melody's cached dynamic rules
  evaluated against downloaded music using the phone's existing rule evaluator.
  Artists browse album-artist groups and can play the group's downloads. Albums
  can play from the first ready track or a selected track. The separate Tracks
  list presents ready tracks across the library. Long lists page within Apple's
  limits. Album track selections retain their original occurrence and file.
- **Trackknife decision:** CarPlay reuses the phone queue, player and Now Playing.
  Connecting does not start playback or change the iPhone's library selection.
  Starting downloaded music switches the phone to its Downloads library.
  Disconnecting cancels a pending selection. The player prepares audio before
  replacing the current queue or speaker item.
- **Trackknife decision:** SiriKit's native `INPlayMediaIntent` resolves playlists,
  albums, artists and tracks from downloads in the app process. Exact cached
  playlist names such as `r345` also match digit-by-digit speech. Melody donates
  a playlist interaction after successful playback when Siri is authorized.
  App Shortcuts also use the downloads while the CarPlay scene or car audio
  route is active. Siri selects the app for a request that omits its name.
- **Trackknife decision:** the dedicated **Melody CarPlay** scheme requests
  Apple's CarPlay Audio and Siri entitlements. Keep it opt-in so Personal and
  ordinary TestFlight builds retain their existing signing requirements.
  The CarPlay archive retains shared App Group storage for the iOS widget and
  includes the companion on the Watch scheme.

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
dropped or duplicated rows, scene delegate selectors, failed selections
preserving playback, and the native Siri handler starting a real downloaded
Opus fixture with the phone set to the server library. **Unknown:** CarPlay
template presentation, locked-phone access to offline files, vehicle audio
interruptions, steering-wheel Siri recognition and wired/wireless disconnects
until qualified with an entitled build and real hardware.
