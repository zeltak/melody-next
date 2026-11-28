# ADR-0290: iOS Siri and Shortcuts playback

Status: Accepted for implementation, 2026-11-13. Device voice qualification open.

## Decision

- **Trackknife decision:** expose transport, dynamic-playlist playback, music
  search, and library selection using App Intents in the containing iOS app.
  Audio actions use AudioPlaybackIntent and the existing AppModel transport,
  downloads, Keychain credentials, and protocol; no new server feature.
- **Trackknife decision:** follow the app's selected library. On this iPhone
  acts only on downloads, including cached dynamic rules. Engine mode addresses
  the selected engine after waiting up to ten seconds for connection and initial
  playback state. Commands are never automatically replayed after failure.
- **Trackknife decision:** playlist entities use cached dynamic-rule IDs and
  names. These are dynamic playlists, not all engine lists. Refresh shortcut
  parameters at app launch and when rules are cached.
- **Trackknife decision:** music search prefers a matching album, then matching
  tracks. Engine track search is bounded to its first 200 results. Local search
  uses the existing download facts and selection implementation. Empty results
  and local loading failures are reported to the caller.
- **Trackknife decision:** publish explicit app-named Siri phrases for transport,
  named playlists, and library selection. Free text music search has a prompted
  parameter and can also be configured in a custom shortcut. No SiriKit media
  extension or unrestricted natural-language media search is claimed.

## Validation

Hosted tests cover phone-only routing, empty queues, missing downloads, unknown
playlists and searches, refusing dynamic.play in phone mode, and playlist entity
lookup by persisted ID/name. Xcode's App Intents metadata processor validates
compiled intents and phrases. **Unknown:** physical-device Siri recognition,
free-text dictation, locked execution and background cold launch until tested
on the user's phone. Build/test success does not establish voice recognition.

Verification on 2026-11-13: all 25 MelodyAppTests passed on the iPhone 18 Pro
simulator. Metadata extraction produced nine actions (including the existing
widget action), seven automatic shortcuts and 18 phrases with no intent/phrase
warnings. The separate Watch companion project's Personal iPhone build also
passed with signing disabled; this checks compilation, not installation.

## Phrase refinement, 2026-11-13

**Trackknife decision:** support “Play [name] playlist in Melody”, “Play playlist
[name] in Melody”, and a prompted “Play a playlist in Melody”. Compact r-plus-
digit names expose spoken digit aliases, such as “R five”. Entity lookup accepts
those aliases and gives exact names priority over substrings. IDs and engine
rules are unchanged. Hosted regressions cover spoken digits, exact-vs-prefix
names and empty input; physical Siri recognition still needs user verification.

Refinement validation: 26 hosted app tests passed; compiled metadata contains
all six playlist phrase templates, and the signed Personal companion build
passed. These checks do not prove Siri's runtime phrase routing.

## Shortcut shuffle option, 2026-11-13

**Trackknife decision:** Play Playlist exposes an optional “Shuffle before
playing” Boolean, default false. Enabled on the phone, it shuffles the selected
queue before loading its first track, preserving the rule's membership/limit.
Enabled for an engine, it awaits playback.set_modes with random=true before
issuing dynamic.play, using the existing engine playback mode. It does not
rewrite the saved rule or restore Random afterwards. Off preserves existing
playlist and playback-mode behavior. A hosted regression checks that shuffled
local playback preserves membership, the limit and the saved rule.

Shuffle validation: all 27 hosted app tests passed. Extracted App Intents
metadata includes the Boolean shuffle option with a false default. The signed
Personal companion build passed.

## Open Search action, 2026-11-13

**Trackknife decision:** a separate foreground App Intent, Open Search, selects
the Search tab and activates its search field, without starting music or changing
the library. It dismisses existing player/output/settings/setup sheets and resets
Search navigation so a previously opened album cannot conceal it. The same
route is available as melody://search. Existing “Search Melody” music playback
phrases are unchanged; new phrases are “Open search in Melody” and “Open Melody
search”. A hosted regression verifies routing, sheet dismissal and preserving
the selected library and queue.

Open Search validation: all 28 hosted app tests and the targeted simulator UI
regression passed. The UI regression opens melody://search over Settings and
checks the selected Search tab, search field and keyboard. Metadata extraction
marks OpenSearchIntent as openAppWhenRun=true; the signed Personal companion
build passed. Siri phrase recognition still needs a physical-device trial.
