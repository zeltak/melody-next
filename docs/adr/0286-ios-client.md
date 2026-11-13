# ADR-0286: A native iOS Melody client

Status: accepted for the initial iOS port; device qualification remains open.

## Context

The personal iOS port uses the Android app at upstream commit
`96ffdeb61e7f5becef653f571fbe606b53b4033c` as its behavior reference. The user
requested remote speaker control, iPhone output and offline albums. M11's
unified engine remains the authority; iOS does not gain a library database,
scanner, queue authority or file mutation implementation.

## Decision

- **Trackknife decision:** `ios/` is SwiftUI, targeting iOS 17+ and iPadOS 17+.
  Its UI-independent Swift package speaks the existing protocol v1 over TCP or
  native URLSession WebSockets, including normally validated `wss` TLS. Control,
  artwork and output-agent connections are distinct. No server changes.
- **Compatibility requirement:** opaque base64 paths, occurrence identities,
  unknown queue fields, engine sequence numbers and request IDs are preserved.
  Mutations are not replayed after ambiguous disconnects. Request counts and
  response buffers are bounded. Passwords are stored only in iOS Keychain.
- **Trackknife decision:** saved engines may stay connected together; one shared
  AVQueuePlayer serves their phone-agent seats. A new owner leaves the previous
  seat paused. Headphone removal and audio interruption pause instead of
  transferring sound to an unexpected route.
- **Trackknife decision:** AVPlayer handles Apple-supported originals. The
  portable BSD-licensed libopus 1.5.2 decoder handles the engine's Ogg Opus files.
  Its Ogg reader checks page order and CRC, handles continued packets and trims
  pre-skip and the final granule. It writes bounded-memory PCM to a private
  decode cache before AVQueuePlayer starts a track. This adds an initial
  download/decode wait; progressive Ogg playback is not claimed.
- **Compatibility requirement:** ReplayGain is applied once at the phone's
  output, held under peak/full scale. Automatic is client policy: Track with
  Random, Album otherwise, relinquished when another client chooses a mode.
- **Trackknife decision:** offline albums are engine-qualified and described
  by atomic manifests. Two ticketed downloads run at a time; completed tracks
  survive cancellation and are reused on resume. Wi-Fi-only is enforced by the
  download session, including after a route change. Private copies are excluded
  from backups; removal requires confirmation and never changes engine files.

## Qualification and bounds

**Unknown:** exact gapless timing, sustained background playback, Bluetooth /
AirPlay route changes and network roaming on a physical iPhone. Simulator
checks do not prove these. Background execution is for real audio, not silent
keepalive. Inactive remote-control sessions may suspend and reconnect when the
app is reopened.

**Proposal:** progressive Opus decoding, automatic LAN/proxy route switching by
engine identity, background URLSession download continuation, offline shuffle /
repeat and offline ReplayGain persistence. These are Android parity gaps, not
implemented claims. Interrupted downloads can currently be resumed explicitly.

An Apple development team is needed to sign and install on a physical iPhone.
The repository and simulator builds do not embed anyone's signing credentials.
