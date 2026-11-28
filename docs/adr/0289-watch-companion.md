# ADR-0289: A small Apple Watch remote and launcher complication

Status: Accepted for implementation, 2026-11-12. Physical Ultra 3 qualification
remains open.

## Decision

- **Trackknife decision:** use an explicit black background and dark appearance
  for the native Watch player and the small mirrored Live Activity, with light
  text and controls. The small activity pairs 60-point artwork with larger
  Play/Pause and Next controls using 44-point touch targets. The system
  “Open on iPhone” affordance is not part of our view; the configured native
  launch replaces the mirrored experience once the Watch app is installed.
  The small mirrored card omits the iPhone-only deep link so the system can
  deliver `NSUserActivityTypeLiveActivity` to the installed Watch app; its
  handler refreshes playback and restores Crown focus. Physical tap-to-launch
  routing was confirmed on the physical Ultra 3 with build 11 after explicit
  `PlaybackCard` registration and a fresh Live Activity.
- **Trackknife decision:** a watchOS 10+ companion controls the session followed
  by Melody on the paired iPhone. Show title, artist, Play/Pause, Next and
  Digital Crown volume. The Watch is a remote, not another audio engine, output
  agent, queue or credential store. It uses Watch Connectivity to the iPhone's
  existing typed playback service. A circular, rectangular or inline WidgetKit
  complication uses the Melody bird icon and opens these controls; it is a launcher, not a live playback
  timeline or a button that silently changes playback from the watch face.
- **Trackknife decision:** engine volume goes through `playback.set_volume` to
  the followed output. Offline volume changes Melody's phone-player gain,
  retained across tracks for that player session. It does not change the
  iPhone's system volume. Clamp input to 0–100 and throttle Crown traffic,
  retaining only the latest requested value while a command is in flight.
- **Compatibility requirement:** bind each mutation to the engine and entry
  displayed on the Watch, and revalidate on the phone before sending it. The
  offline entry is an opaque album/slot token, distinct for duplicate tracks;
  source paths are not sent to the Watch. Widgets reuse the same service and
  token. These are ephemeral controls, with no persisted identity migration.
- **Trackknife decision:** send status in application context and use live
  messages with replies for controls. Never queue a skip, replay a mutation,
  or silently switch engines when a Watch command fails. Requests expire after
  20 seconds; the Watch times out a reply after 15 seconds. The phone keeps a
  bounded, process-lifetime cache of 64 completed request IDs and at most four
  in flight so duplicate delivery cannot repeat a skip. The phone retains
  passwords in Keychain; the Watch receives only display metadata, state,
  opaque control identifiers and volume. Reachability errors prompt reconnect.
- **Trackknife decision:** `project-watch.yml` generates the separate
  `MelodyWatch.xcodeproj`, including the Watch app and complication inside the
  iPhone companion. The normal iPhone project remains buildable without a
  registered Watch or watchOS runtime. The Watch build uses Personal signing
  and needs neither an App Group nor a CarPlay entitlement. Developer Mode,
  trust, pairing and a valid Watch provisioning profile still apply.

## Validation and limits

**Installation correction, 2026-11-12:** the first generic companion build had
Watch profiles containing only the iPhone UDID. The iPhone accepted the embedded
bundle, but the user reported that tapping Install did not install on the Ultra
3. That build/install result must not be used as Watch deployment evidence.
The installer now requires the actual Watch UDID, builds for that destination,
verifies both Watch profiles cover it and have not expired, and checks the
Watch's installed-app list after direct installation. Tests cover rejecting a
phone-only profile and requiring both device registration and valid expiry.
**Physical installation verified, 2026-11-12:** after initiating pairing from
the Watch's Developer Mode → Devices menu, Xcode 27.2 discovered the Ultra 3.
The destination build registered the Watch, both embedded profiles passed
Watch-UDID and expiry validation, and direct installation succeeded. The Watch's
installed-app list reports Melody 0.1.0 build 9. Both the native app and embedded
complication extension appear in its running-process list. A physical screenshot confirms the native black player, track metadata and
volume display. The iPhone was subsequently locked, preventing a fresh app
launch; controls, Crown behavior and watch-face placement still need physical
qualification with Melody open on the phone;
a mirrored iPhone Live Activity is a separate surface.

The phone now exposes the actual Watch Connectivity pairing/install/reachability
state in Settings. The mirrored iPhone Live Activity opts into the small activity
family on iOS 18+, with a compact title/artwork/transport layout. The native Watch
target names `PlaybackCard` explicitly in both
`WKSupportsLiveActivityLaunchAttributeTypes` and the matching build setting,
rather than relying on an empty catch-all array, so an installed
companion can launch from that activity. Both iOS 17's normal activity layout
and the existing system launch fallback are preserved; mirroring does not bypass
native Watch provisioning or make a complication available before installation.

Crown commands originate from the user-facing Crown binding, rather than an
observer that also fires while adopting phone-side volume updates. Incoming
status changes do not themselves request a volume mutation. The mirrored
iPhone activity has no native Crown handler.

Build both Watch app and complication for watchOS simulator and device targets;
build and sign the companion. Hosted tests cover expired/unbound/invalid
commands, bounded duplicate suppression and concurrency, Unicode snapshots,
offline gain limits, duplicate-track slots and stale-control rejection. iPhone
UI tests guard normal navigation after adding the bridge.

**Unknown:** interactive Crown feel, complication placement, Watch-to-phone
background waking, locked-phone Keychain access and disconnected-watch behavior
until tested on the user's Ultra 3. The Mac initially has the watchOS SDK but
no watchOS simulator runtime and no Watch visible to Xcode. A successful build
does not prove paired-device messaging. Do not claim autonomous playback,
independent engine access, live complications or system-volume control.

**Trackknife decision, physically verified in build 11:** renew the remote Live Activity once
per app build while music is playing and the phone app is active, so an activity
created before native Watch installation does not retain its prior launch routing.
This recreates only the activity; it does not issue an audio transport command.

**Physical launch verification, 2026-11-12:** the iPhone console recorded a new
Live Activity for build 11, the Watch screenshot showed its larger artwork and
Play/Pause/Next layout, and the user confirmed tapping the card opens native
Melody. This verifies the combined explicit registration and fresh-activity
change; it does not isolate which change resolved the old fallback.

## Watch output picker, 2026-11-12

**Trackknife decision:** the native Watch player's speaker button opens the same
Where it plays choices as the phone, using typed output snapshots and a shared
phone-side `outputs.select` service. The engine owns the available and selected
outputs. Refresh the list on opening, mark the current choice, and disable
offline destinations. Bind destination selections to the displayed server and
playback source. A track does not need to be selected to change the output.
Output commands retain the existing expiry and duplicate suppression. Opening
the picker cancels unsent Crown volume changes and releases Crown focus.
Each Crown step changes volume by five percentage points within 0–100.
While the Crown turns, the volume shown is the Crown's: the iPhone's reply
can still carry the volume from before the engine applied the change, and
adopting it turned the Crown back, so a few turns seemed to do nothing. The
iPhone's volume is adopted again once the Crown has been still for two
seconds. A volume command not answered in three seconds is given up rather
than holding the Crown for fifteen; the Crown's latest value is what is sent
next. Volume traffic does not disable the transport buttons, and the Crown
takes back focus whenever no picker is open. Sensitivity is medium.

The complication draws the Melody bird from the desktop's vector
(`packaging/icons/melody.svg`): in full colour, with its cream edge for
dark and light faces; on tinted and vibrant faces, one colour with its eye
and record cut out and `widgetAccentable` -- the opaque app icon came out a
black square there.

In downloads mode, the picker shows the last-used server's destinations.
Selecting one explicitly switches the phone and Watch to that server once it
accepts the request. The phone pauses downloads playback and retains its queue
and position. A disconnected server or a server changed since the Watch
displayed the picker cannot accept a selection.

**Physical verification:** build 12 was installed directly on the Ultra 3; the
user confirmed the new speaker button opens a picker with the phone destinations.
Seven hosted Watch tests passed. The signed complication asset catalog contains
the Melody bird icon.

**Unknown:** actual output switching and complication icon rendering in each
watch-face appearance until tested on the Ultra 3. Hosted tests cover unavailable
outputs, missing destinations, old snapshot decoding, publication on output
changes, and refusing to move offline playback or target a stale engine.

## Energy audit, 2026-11-12

**Trackknife decision:** the Watch remote and static launcher must not poll for
status or outputs. The output picker now waits for readiness via observation,
replacing its 100 ms busy-wait. Appearance activation follows actual scene
phase, repeated activation is ignored, and inactive Crown input is rejected.
Crown sends are coalesced to one pending value
and canceled when the scene becomes inactive. Phone application contexts exclude
time-only changes and skip identical track/volume/output states. The static
complication requests no scheduled reloads. The signed native app has no
background modes or audio/location/workout/extended-runtime entitlements.

The mirrored iPhone Live Activity remains separate: the phone refreshes its
freshness timestamp about once per minute during continued engine updates, in
addition to track/transport/artwork changes. It is not an always-on native Watch
loop and is still subject to system delivery budgeting.

**Unknown:** battery percentage per hour attributable to Melody. Source and
signing inspection do not establish measured energy usage. Short development
traces cannot substitute for disconnected, several-hour normal-use comparison;
Power Profiler is documented for iPhone/iPad, not Apple Watch.

**Runtime limit:** Instruments Activity Monitor attempts by process name, PID
and all-process capture did not produce a valid trace (process lookup / device
boot-timeout failures). No measured CPU percentage or battery drain is claimed.
Hosted regression checks cover clock-only snapshot changes not triggering Watch
context publication while actual track/volume changes still do.
