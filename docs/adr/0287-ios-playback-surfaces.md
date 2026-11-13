# ADR-0287: iOS playback controls, lyrics and widgets

Status: Accepted for implementation, 2026-11-12. Physical-device widget and
background qualification remains open.

## Decision

- **Trackknife decision:** reuse the icon from the user's installed desktop
  Melody app. Use cool gray surfaces, blue controls, and system dark-mode colors.
  The compact player has a metadata row above centered Previous / Play-Pause /
  Next controls, with output selection at the right edge. Buttons retain
  accessible labels and at least 44-point hit regions.
- **Trackknife decision (2026-11-12 refinement):** the iOS icon is an opaque
  1024-square adaptation of the desktop bird, with its cream groove background
  extending to every edge. There is no baked-in outer tile, white padding or
  rounded mask. The compact player follows the annotated reference: cropped
  artwork fills the left edge for the full 124-point card height; title and
  artist are centered above centered 29/38-point skip/play icons with 56-point
  hit regions. Output selection stays at the far right. Artwork uses aspect
  fill rather than distorting the album cover, and transport spacing adapts to
  narrower phones.
- **Trackknife decision:** Lyrics in the full player overlays the cover. Fetch
  `catalogue.lyrics` only while visible, keyed by engine, encoded track path and
  catalogue revision. The engine reads tags and sidecars and parses timings;
  iOS displays the returned lines and highlights their current timing. There
  is no network lyrics provider, file write or client-side tag parser. Offline
  albums currently do not retain lyrics and say so. Failed requests are shown
  separately from tracks without lyrics.
- **Trackknife decision:** actual iPhone audio uses MediaPlayer's native Now
  Playing card with artwork, timing and transport commands. Remote speakers
  use a foreground-started ActivityKit Live Activity with title, artist and
  transport buttons, avoiding claiming the phone's audio session for remote
  playback. The remote activity becomes stale after 90 seconds without an
  update. It stays available while paused, per the user’s explicit preference,
  and ends immediately when the engine reports stopped, disconnects, loses its
  current occurrence, or playback moves to the phone. A selected/cached track
  alone does not keep it alive. Connection transitions notify the client even
  without a final playback event. Cleanup precedes artwork/widget file work
  so storage errors cannot prevent removal. iOS can suspend remote connections; no silent audio or background
  keepalive is added. Live Activities can be disabled by the user.
- **Trackknife decision:** the medium Home Screen widget shares only a current
  playback snapshot and a downsampled cover through an App Group. No passwords,
  tickets or library paths are shared. App intents execute in the containing
  app through `AudioPlaybackIntent`, using its existing engine connection or
  offline transport. A stale engine or occurrence is rejected before a command
  is sent; mutations are never automatically retried. A closed remote app
  does not promise a live widget: the widget shows the last published state.
- **Trackknife decision:** the `Melody Personal` scheme uses a `Personal`
  configuration without App Group entitlements. It includes the Live Activity
  but excludes the Home Screen widget, which needs shared playback data and
  artwork. `Melody` Debug / Release include both surfaces and the App Group,
  ready for paid-team provisioning; the full build is also simulator-testable.
  A Personal Team can continue installing and renewing local development builds.
  The personal Live Activity carries a small JPEG thumbnail in its content
  state, without a shared artwork container. Native local-audio Now Playing
  still has its full cover art.

## Amendment: artwork without an App Group

**Trackknife decision (2026-11-12):** carry a bounded thumbnail directly in the
Live Activity state. Generate it on the serialized artwork worker, trying sizes
from 80 down to 32 pixels and several JPEG qualities. Measure the entire encoded
state, including base64 expansion, against a 3,800-byte budget under ActivityKit's
combined 4 KiB limit. Bound display-only title/artist lengths, preserving exact
engine and occurrence IDs. Prefer the larger shared cover when available; use
the inline thumbnail otherwise. Missing/invalid artwork keeps the disc fallback.
The Lock Screen uses a separate artwork/metadata row above full-width centered
transport: 29-point skip symbols, a 40-point play/pause symbol, and 56-point hit
regions. The standard-size card fits the 160-point Lock Screen presentation.

The Home Screen widget still requires an App Group and remains excluded from
Personal builds. A Live Activity's inline state cannot supply a Home Screen
widget's timeline. Do not list a placeholder widget as a working playback widget.

## Validation

**Watch mirroring correction (2026-11-12):** the original Live Activity only
provided a phone layout. iOS 18+ now opts into the supplemental small family and
shows a compact artwork/title/artist/transport card on the Watch Smart Stack.
The iOS 17 registration remains available. The native Watch app separately opts
into Live Activity launch via its Info.plist. These changes do not install that
app or its complication; a mirrored activity can still offer the iPhone handoff
until native installation is completed. Actual Watch rendering remains a device
qualification item.

Core tests cover absent versus malformed lyrics, Unicode and line preservation,
and timed highlighting after intro/seek. Hosted tests cover stale widget
engine/occurrence rejection, snapshot clock behavior, and actual JPEG thumbnail
round trips within the complete encoded Live Activity payload budget without an
App Group. A UI test covers compact
transport placement and opening the lyrics overlay. Simulator and Personal
device builds include the extension. **Unknown:** sustained Lock Screen updates,
device App Intent execution, widget artwork refresh and paid-team provisioning
until tested on the physical phone with the appropriate signing profile.

**Lifecycle correction, 2026-11-12:** a stale date only marks a Live Activity as
outdated; it does not end it. The app now removes stopped/disconnected remote
activities with immediate dismissal while retaining paused resume controls.
Force-quitting the phone app cannot guarantee a cleanup callback or a final
engine event; a system-hosted activity can remain until dismissed or the app
runs again. No background keepalive or APNs service is added to disguise that
platform limit. Tests cover stopped states with retained entries, disconnects
with cached playing state, local handoff, empty occurrences and paused
retention, plus one cleanup notification per actual connection transition.
