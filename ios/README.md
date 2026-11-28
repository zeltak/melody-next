# Melody for iPhone and iPad

Native SwiftUI port of Carnager's Android Melody app, on the isolated
`feature/ios-client` branch. Requires iOS/iPadOS 17+ and protocol v1; a level 13+
engine provides structured now-playing metadata. The server currently at
`192.168.1.111:6603` works without modification.

## What is included

- Bonjour discovery, manual TCP / `ws://` / `wss://` addresses, Keychain
  passwords, saved engines and reconnecting connections.
- Paged artists, albums and recent releases; album tracks, live covers, search
  and engine lists. Library refresh reads the index, never scans the filesystem.
- Engine queue and Up Next, occurrence-qualified playback, removal / reordering,
  output selection, seek, volume, shuffle / repeat, ratings and ReplayGain.
- The iPhone as a discoverable engine output, original streams over Wi-Fi and
  Opus on metered routes, reuse of downloaded tracks, a shared player for engine
  seats, next-track preloading, audio interruptions and route-loss handling.
- Offline albums downloaded with engine tickets (128/192/256 kbps Opus), two
  tracks at a time, progress, cancellation and resumable partial manifests.
- Private offline playback, Now Playing metadata and system transport commands,
  and the system AirPlay / Bluetooth picker. No music-file write implementation.

The app uses the desktop Melody bird icon adapted for iOS. The UI uses Apple's native components and
scales on iPhone and iPad.

## Build

Xcode 27 is installed at `/Applications/Xcode.app` on Studio. The scripts select
it with `DEVELOPER_DIR`; the Mac's global developer-tool selection stays as-is.
Install XcodeGen if needed (`brew install xcodegen`), then:

```sh
cd ~/dev/melody-ios
./ios/scripts/build.sh
```

Open **ios/Melody.xcodeproj**, choose the **Melody** scheme and an iPhone
simulator, then Run. The generated project is included; regenerate it with
`cd ios && xcodegen generate` when editing `project.yml`.

For a real iPhone while enrollment is pending, choose the **Melody Personal**
scheme, choose your Personal Team for both Melody and MelodyWidgets in
**Signing & Capabilities**, select the connected iPhone and Run. No team or private
certificate is committed here. A simulator `.app` cannot be installed on an iPhone.

In the app, pick a nearby engine or enter your server's address and Melody
password. Accept local-network access when iOS asks. Choose the iPhone in
**Where it plays** to listen on it; the engine remains responsible for the queue.
Touch and hold an album to keep it offline. Downloaded albums appear in the
Downloads tab and do not need the server once complete.

For a TestFlight candidate with the Watch companion, archive the **Melody**
scheme from `MelodyWatch.xcodeproj` with the **Release** configuration. Use
the paid signing team and a build number higher than the last upload. The
iPhone and widget App IDs must both include `group.org.zeltak.melody.ios`
for shared playback data. The app includes a privacy manifest for its
on-device preferences and download/cache file metadata.
Run `xcodebuild -exportArchive` with `/usr/bin` first on `PATH`: Xcode
packages the IPA with `rsync`, and Homebrew's rsync 3.x fails it with
"Copy failed" (`PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild …`). The app
declares `ITSAppUsesNonExemptEncryption` NO, so no build asks about export
compliance.

## Playback controls, lyrics and widgets

The app icon adapts the bird from `/Applications/Melody.app/Contents/Resources/AppIcon.icns`
(the installed desktop Dock app, 2026-11-12). Its iOS artwork was edited with
imagegen to extend the cream groove background edge to edge in an opaque
1024×1024 square; iOS applies its own rounded mask. The interface follows the
desktop's cool gray surfaces and blue accent, adapting to system dark mode.
The compact player has full-height artwork at the left edge, centered title and
artist above larger centered transport controls, and output selection at the
far right. Album covers fill the artwork area with a proportional crop.

Open the full player and tap **Lyrics** to overlay engine-read embedded lyrics
or a sidecar over the cover. Timed lines highlight as playback progresses. No
lyrics are fetched from the internet. Offline downloads do not yet include
lyrics. Tap **Hide lyrics** to return to the cover.

When the phone produces audio, iOS's native Lock Screen / Control Center player
shows artwork and Previous / Play-Pause / Next. Remote speakers instead use a
Live Activity started while Melody is foregrounded and music is playing. Allow
Live Activities for Melody in iPhone Settings if prompted. The activity is
updated while iOS lets Melody run; after 90 seconds without updates it becomes
stale. Personal builds carry a small album-art thumbnail directly in the Live
Activity; full builds prefer the larger shared cover. The Lock Screen controls
occupy a centered row with larger skip/play-pause symbols and 56-point hit regions.
No background keepalive is used.

The medium **Melody playback** Home Screen widget contains artwork, track / artist
and transport buttons. It is included in the full **Melody** scheme (Debug and
Release) with `group.org.zeltak.melody.ios` enabled for both app and extension.
Once the paid account is active, select that team and allow Xcode to provision
the App Group; then install, open Melody, play music, and use Home Screen → Edit
→ Add Widget → Melody. Only current metadata and a thumbnail enter the group;
credentials stay in the app's Keychain. The widget shows the last published
state when the app is suspended. Controls reject an outdated engine/track.

The **Melody Personal** scheme has no App Group entitlement and includes only
the Lock Screen Live Activity extension. It keeps free-account installs working;
the Home Screen widget is prepared and simulator-buildable until paid-team
signing is available. See [ADR-0287](../docs/adr/0287-ios-playback-surfaces.md).

For a repeatable local install, unlock the paired phone and run:

```sh
./ios/scripts/install.sh YOUR_TEAM_ID YOUR_IPHONE_DEVICE_ID
```

Find the device ID with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun devicectl list devices` (one command). The script builds for a generic
physical iPhone and installs over the existing app, preserving its data. It does
not publish or upload a build. A Personal Team profile normally lasts seven days;
Xcode refreshes it when necessary using the signed-in Apple Account.

## Library export and this iPhone's library

The external **Library export** plugin (`~/dev/melody-library-export`,
its ADR-0005) prepares tracks for an iPhone destination on the server --
its own format and filter, e.g. Opus 128 for tracks rated three stars and
up. **Settings → Library export** collects them: the app finds the plugin's
service on the network (`_melody-export._tcp`, port 6620) and pairs with
the Melody password it already keeps for that server's engine, matched by
the engine id the service names; a six-digit code from the plugin's panel is
the fallback. **Sync now** downloads two files at a time, checks each
against its SHA-256 before keeping it, files it with the offline albums by
album, and confirms it to the server, which only then counts it as
delivered. An interrupted sync resumes; a file already kept is confirmed
without downloading it again. The token is kept in Keychain.

The library at the top left switches with one tap between the engine
browsed last and **On this iPhone**; touch and hold for every engine. On
this iPhone, Library shows the downloads by artist, album and most recently
kept, and Search looks through them; every track plays without the server.

**The toggle says whose playback the player is.** The mode chosen at the
top alone decides what the player, Now Playing, the lock screen and the
Watch show and control. Back to an engine, this iPhone's own playback
pauses -- its queue and place kept for coming back -- and the player shows
the engine. Starting playback on the phone from anywhere (Downloads,
CarPlay) switches to On this iPhone, so the two never disagree.

**On this iPhone, no engine's playback can be changed from the phone.**
Every change to an engine's playback or outputs goes through one function
(`EngineSession.command`), which refuses `playback.*` and `outputs.*` while
the app is On this iPhone -- whatever asked: a button, the lock screen, a
Live Activity, the Watch, headphones. Above it, remote controls naming an
engine are refused, the Watch is shown the phone's playback, and headphones
unplugged while the phone was an engine's speaker pause the phone, not the
engine. Browsing and syncing ratings go on.

**On this iPhone controls only this iPhone.** The mini player, Now Playing,
play/pause/next/previous/seek and their lock-screen and Watch counterparts
act on the phone's own player; with nothing loaded they show *Nothing
playing on this iPhone* and never reach a server, whatever it is playing.
*Where it plays* and the server's shuffle and repeat are not offered, and
the Queue tab shows this iPhone's queue -- an album, a playlist -- not the
server's (`testOnThisIPhoneNothingReachesOrShowsTheServer`).

**Playlists from the downloads.** Library → Playlists lists the engine's
dynamic playlists (`dynamic.rules`, kept for when the phone is away) and
plays one from what is on the phone: the rule's query, limit, shuffle and
grouping by album or artist, as the engine plays it from its library. The
phone answers the part of tkq-1 its downloads can: ratings, title, artist,
album, date and years, AND / OR / NOT and parentheses; an unrated track is
matched only by `rating MISSING`, as in the engine. A rule that needs the
server -- listening history, days since added, SORT BY, other fields -- is
shown with why and not played (`LocalRulesTests`). Ratings are kept with
the downloads: when connected to the engine the app reads every track's
rating in one sweep, every six hours or on *Update ratings now*, so a track
rated again moves between playlists.

**Ratings go back to the engine.** A downloaded track is rated from its row
(touch and hold) or Now Playing, away from the server too: the phone has it
at once, and keeps the change -- with the rating it knew before -- until it
reaches the engine, sent as soon as the app connects to it. The engine is
the truth: if it no longer has the rating the phone knew, the track was
rated elsewhere meanwhile, and the engine's stands until the user chooses
(*Rated in two places*, in Library → Playlists). Then every downloaded
track takes its engine's rating (`RatingOutboxTests`,
`testRatingADownloadQueuesItForTheEngine`).

**Covers and lyrics come from the files.** Exported files carry their
source's cover and lyrics in the Opus metadata header. A downloaded album
without a kept cover takes the one embedded in its first file -- read once,
in the background, and kept -- so lists, the player and the lock screen show
it away from the engine. On this iPhone, lyrics are read from the playing
file: timed (LRC) lines follow the music, plain text is shown as it is
(`OpusMetadataTests`; on real exported files, 14-48 ms each).

Converted files carry their cover in the Opus metadata header, often
several hundred kilobytes: the decoder accepts a header up to 16 MB while
keeping audio packets to 64 KB (`testOpusWithACoverSizedMetadataHeaderDecodes`).

## CarPlay (prepared; entitlement pending)

The first CarPlay interface lists downloaded albums and their tracks, and opens
Apple's standard Now Playing screen. Unfinished tracks are disabled; long lists
page within CarPlay limits. It shares the iPhone player, artwork and transport
commands. Connecting CarPlay itself does not start music or switch an engine's
speakers. Download music before leaving home; online library browsing and Siri
library intents are not included in this increment.

**Before account approval:** start an offline album in Melody on the iPhone,
connect CarPlay, and try the car's system Now Playing screen. The existing phone
audio / MediaPlayer integration supplies artwork and transport for this screen.
There will be no separate Melody browser icon with a Personal Team profile.
This route still needs testing in the user's vehicle.

**Full CarPlay:** an active paid account also needs a separate approved
[CarPlay audio entitlement request](https://developer.apple.com/contact/carplay).
After approval, enable `com.apple.developer.carplay-audio` on
`org.zeltak.melody.ios` and provision a matching profile as described in
[Apple's instructions](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements).
Use the **Melody CarPlay** scheme / **CarPlay** configuration and select that
team/profile in Xcode. This configuration needs only the CarPlay entitlement;
it excludes App Groups and the Home Screen widget, so their provisioning is
independent. Personal builds remain installable using the existing install script.

The CarPlay configuration is compiled and its app logic can be tested locally;
that does not qualify the car display. Apple's simulator also requires the app's
CarPlay entitlement. Test it in the simulator's CarPlay display and then in a
real wired/wireless vehicle, including locked-phone access, interruptions and
steering-wheel transport. Those checks remain open; see
[ADR-0288](../docs/adr/0288-ios-carplay.md).

## Apple Watch companion (Ultra 3; watchOS 10+)

The Watch app shows the current track, Play/Pause, Next, Where it plays and Digital Crown
volume. It controls whichever Melody session the iPhone follows, including
desktop speakers or the phone's offline player. The Crown changes the engine
output volume, or Melody's offline player gain; it does not change iPhone system
volume. Crown updates are throttled, skips are never queued for later, and
stale engine/track controls are rejected. The paired iPhone must be reachable;
the Watch does not connect directly to engines or play music independently.

The complication opens these controls. Circular, rectangular and inline face
slots are supported. It does not claim live track information on the watch face
and does not require an App Group. No engine password is copied to the Watch.

Generate the separate companion project and open it:

```sh
cd ios
xcodegen generate --spec project-watch.yml
open MelodyWatch.xcodeproj
```

Choose **Melody Watch**, your paired Ultra 3, and your development team for the
Watch app and complication. Enable Developer Mode in Settings on the physical Watch on your wrist (gray gear) →
Privacy & Security and accept the trust/restart prompts. Run from Xcode to
register/provision the Watch when necessary. The **Melody Watch Companion**
scheme embeds the Watch app and complication in the iPhone app with Personal
signing, without CarPlay or App Group entitlements. A generic build can sign
successfully while its profiles include only the iPhone. That does not establish
that the Watch can install the app. The Watch must be discovered and registered
for development, and its own UDID must be covered by both embedded Watch profiles.

For local iPhone updates that include the Watch bundle, use:

```sh
./ios/scripts/install-watch.sh YOUR_TEAM_ID YOUR_IPHONE_DEVICE_ID YOUR_WATCH_UDID
```

The installer builds against the actual Watch destination, checks both profiles
for the Watch UDID and expiry, installs the phone companion and Watch app, then
queries the Watch's installed apps before reporting success. A phone-only install
is not reported as a verified Watch installation. On the Watch, open Melody,
then edit a face, select a compatible complication slot, and choose **Melody
controls**. Start music in Melody on the phone once before trying the remote.

Developer Mode is on the physical Watch itself, not the iPhone Watch app’s
Privacy page. If it is missing on the Watch, first connect its paired iPhone to
the Mac by USB, unlock both devices, and use Xcode's Device Hub / run destination
picker to discover and pair the Watch with the Mac. Accept Trust prompts. Apple
notes that Developer Mode appears only after Mac pairing is initiated or was
previously completed. Then enable it under Watch Settings → Privacy & Security,
restart and confirm Turn On / Trust. See
[Apple's Developer Mode guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device).
Do not unpair the Watch from the iPhone as a troubleshooting prerequisite.

On watchOS 27, enabling Developer Mode alone does not finish Mac pairing.
Keep Device Hub's **+ → Pair Nearby Device…** dialog open with the
iPhone/iPad/Watch category selected. On the physical Watch, return to Developer
Mode, scroll below the toggle to Devices / Paired Devices, and select **Pair
with <your Mac>**. Confirm the matching pairing codes directly on the devices.
Only then should the Watch appear as an Xcode destination. First-time developer
support preparation can take longer than an ordinary reconnect; the installer
allows two minutes for the destination to become ready. This flow was verified
on the Ultra 3 with Xcode 27.2: build 9 passed both Watch-profile checks, installed
directly, appeared in the Watch app list, and started its native app and
complication extension. Physical control behavior still needs qualification.

An iPhone Live Activity mirrored to the Watch is separate from the native Watch
app and complication. iOS 18+ builds now opt into the small activity family and
render artwork, track details and transport in a compact card. Both this small
Watch activity and the native Watch player use an explicit black background
with a dark appearance and light text. The small card uses 60-point artwork and
larger Play/Pause and Next buttons with 44-point touch targets. Physical
appearance remains unverified. The Watch target
also explicitly names `PlaybackCard` for Live Activity launch support in its
Info.plist and build settings so an installed native companion can
open from that card. The small Watch card uses the default Live Activity
launch event rather than the iPhone-only player URL; the native app handles
that event by refreshing playback and focusing the Crown. Build 11 names
`PlaybackCard` explicitly in both the Watch Info.plist and build setting, and
renews the remote Live Activity once per build while music is playing and the
iPhone app is active. The user confirmed that tapping the fresh build 11 card
opens native Melody on the Ultra 3. Until it is installed, the system may still offer “Open on
iPhone”; this launch control belongs to watchOS, not our view. The card does
not prove native installation and does not run the native Digital Crown volume
handler. A complication requires the native app and its extension to be installed. Melody’s iPhone Settings →
Apple Watch section reports the actual Watch Connectivity pairing/install state.

Use `install-watch.sh` with the registered Watch UDID for subsequent updates.
The normal `install.sh` and `Melody.xcodeproj` intentionally remain phone-only
so development can continue when a Watch is not registered. All source is shared
between the projects; this is a build destination choice, not a second player.

Watch/complication simulator and device builds and phone-side command tests pass.
This Mac has the watchOS SDK but initially no watchOS simulator runtime and no
Watch visible to Xcode, so paired-device messaging, interactive Crown behavior
and watch-face placement still require Ultra 3 testing. See
[ADR-0289](../docs/adr/0289-watch-companion.md).

## Tests and live read-only probe

```sh
cd ios
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test -j 8
xcodebuild -project Melody.xcodeproj -scheme Melody \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES test
MELODY_SERVER=192.168.1.111:6603 MELODY_PASSWORD=... swift run MelodyProbe
# WebSocket path to the same engine:
MELODY_SERVER=ws://192.168.1.111:6604 MELODY_PASSWORD=... swift run MelodyProbe
```

Core tests cover framing, UTF-8 boundaries, concurrent RPCs, authentication,
timeouts, disconnects, raw-path / large-integer preservation, occurrence IDs,
proxy stream URL rewriting, Automatic ReplayGain, and real Opus decode / CRC /
sample-accurate trim. iOS tests cover persistent offline files, AVFoundation's
ability to play a decoded real Opus fixture, independent agent seats and setup /
tab navigation. Live probes are read-only and do not replace the user's queue.

Verified on Studio on 2026-10-15: simulator build, unsigned iPhone-target build,
eight core tests, three hosted iOS tests (including Keychain round trips), and
setup/tab UI tests passed. A separate live UI test connected to foobar and loaded
its artists. TCP and WebSocket probes authenticated successfully; a real ticketed
Opus track downloaded and decoded successfully. These checks left the existing
server playback queue unchanged. A signed Personal build with the Live Activity extension was installed on the
physical iPhone on 2026-11-12. Eleven core tests, six hosted app tests and two
UI tests passed for the playback-surface update. The full simulator build
includes the Home Screen widget. Full-device signing was attempted and rejected
because the current profiles do not include the requested App Group. Audio
routes, background playback and widget execution still need device qualification.

## Current limits

This is an initial native port, not a claim of complete Android parity. Tracks
are downloaded to a private cache before playback; this is not progressive
Ogg streaming. Exact gapless behavior and sustained background/route behavior
need physical-iPhone testing. AVQueuePlayer preloading is implemented but sample
seamlessness has not been measured on a device. Offline downloads run while iOS
allows the app execution and resume explicitly after suspension; they are not
background URLSession jobs. Automatic LAN/proxy switching, offline shuffle /
repeat and offline ReplayGain persistence remain unported. See
[ADR-0286](../docs/adr/0286-ios-client.md).

## License

Original sources are GPL-3.0-only, as in the parent project. The included Opus
1.5.2 source has its original BSD license and copyright notices in
`Vendor/opus/COPYING` and `Vendor/opus/AUTHORS`. Source is vendored to make the
build repeatable and avoid a binary codec dependency. The real sine-wave test
fixture was generated locally using FFmpeg; it contains no copyrighted music.

The native Watch player's speaker button opens **Where it plays**. It refreshes
the phone's followed engine output list, marks the selected output, and disables
offline outputs. Selections use the same phone service as the iPhone picker,
with extra engine/entry validation for Watch requests. Offline downloads remain
on the iPhone. The launcher complication uses the Melody bird icon. The user
confirmed the build 12 picker shows destinations on the Ultra 3; actual output
switching and icon appearance across watch faces remain to be qualified.

### Watch energy qualification

The native remote uses no repeating status timer or background audio/location/
workout session. Context snapshots exclude elapsed-time-only changes, the
complication is static, Crown requests are coalesced, and inactive scenes cancel
unsent volume work. Build 13 replaces the output picker's temporary 100 ms
polling loop with observation and only treats the Watch as active when its
scene is active. Eight hosted Watch tests pass, including a regression check
that engine clock ticks do not cause context publication.

This is a code/capability audit, not measured battery qualification. Instruments
Activity Monitor failed to capture a valid Watch trace on this setup, and
Apple's Power Profiler is documented for iPhone/iPad. The mirrored iPhone Live
Activity still refreshes about once a minute during continuing engine events.
To assess real impact, compare several hours of similar normal use with and
without Melody activity, away from profiling/debug connections, keeping display
and workout usage comparable. Do not claim a battery percentage per hour from
builds, simulator tests or short connected development sessions.

### Lock Screen card lifetime

The remote playback card stays visible while paused so it can resume music.
It is removed immediately on a reported stop, engine disconnect, empty playing
occurrence or handoff to the phone, including when the engine retains its last
selected track. Merely closing the interface does not stop engine-owned music.
Force-quitting the iPhone app may leave an existing system-hosted Live Activity
until it is manually dismissed or the app runs again; its 90-second stale date
marks old content but does not automatically remove it.

## Siri and Shortcuts

Open Melody once after installing the build. In Shortcuts, add an action and
search for Melody: **Play**, **Pause**, **Play or Pause**, **Next Track**,
**Previous Track**, **Play Playlist**, **Play Music**, and **Switch Library**.
Play Playlist offers the dynamic playlists cached from your engine, such as
r5 or r345. Connect to the engine in Melody first to refresh those choices.

Registered Siri phrases include “Play Melody”, “Pause Melody”, “Next track in
Melody”, “Previous track in Melody”, and “Play Five Stars in Melody” (use your
playlist's actual name). Say “Search Melody” or “Play music in Melody” to be
asked for an album, artist or track. Play Music also accepts fixed text or
input from another action in a custom shortcut; name that shortcut for a
one-step Siri command for a favorite album or track.

Actions follow the library selected in Melody. **On this iPhone** searches and
plays downloaded music only; engine mode controls the selected engine and its
current outputs. **Switch Library** can precede playback in a shortcut to make
the destination explicit. Say “Switch Melody to my downloads” or “Switch Melody
to my engine.” If an older development shortcut saved the previous local
library option, select **My Downloads** again. Search prefers a matching album, otherwise matching
tracks; engine track searches use the first page (up to 200 tracks). These
are App Intents, not a SiriKit media-search integration promising arbitrary
“play [anything] in Melody” sentences.

Simulator tests and metadata extraction verify registration and action routing.
Siri recognition, prompted dictation, locked-device execution, and background
launch need physical-device testing. No new engine protocol or signing
entitlement is introduced. See [ADR-0290](../docs/adr/0290-ios-siri-and-shortcuts.md).

Playlist voice wording also includes “Play r5 playlist in Melody” and “Play
playlist r5 in Melody”. Compact names such as r5 and r345 advertise the spoken
aliases “R five” and “R three four five”. Say “Play a playlist in Melody” to
be prompted for its name. Exact name matches take priority over partial names
(so r5 does not also select r50); distinct rules sharing a name remain distinct.

**Play Playlist → Shuffle before playing** is an optional toggle in the
Shortcuts action's expanded options. It defaults off, preserving existing
playlist behavior. When enabled, phone mode shuffles the selected downloaded
tracks before starting the first one; engine mode enables Random playback before
starting the playlist. The saved playlist definition is unchanged. Engine Random
remains enabled afterwards, matching the app's Shuffle control.

**Open Search** is a separate Shortcuts action that brings Melody to the
foreground on the Search tab with its search field active. Say “Open search in
Melody” or “Open Melody search”. It keeps the selected library and leaves
playback running. This opens the screen; **Play Music** remains the action for
searching by voice and starting a result. The URL `melody://search` opens the
same screen.
