# Changelog

## 2.2.0 - 2026-09-27

### Added
- Audio output selection for initialized BASS devices, with refresh and a saved
  device preference. Switching affects only Radio's channel.
- Optional Background play keeps audio and automatic track advancement active
  while unfocused, preserving manual pauses.
- Album-based music browsing with title/artist/album search, sorted playback
  selection and detailed library/queue rows. Background tag indexing reads local
  metadata and durations without interrupting playback.
- Radio-owned BASS channels with independent volume/mute, background station
  connects, finite-stream seeking and automatic MoonLoader fallback. A bundled
  GPL native helper safely retires stalled connects after Lua reload/unload.
- Radio song and local-file metadata, title notifications, and a timestamped
  20-track session history with clipboard actions.
- Modern Now Playing controls and a rounded compact HUD with Font Awesome icons,
  seek preview, ten-second skips, hover volume, repeat modes and shuffle order.
- Optional playback/volume hotkeys, station editors, row double-click playback,
  drag ordering, filtered Add all, Play next and confirmed queue clearing.
- Now Playing shows local embedded/sidecar covers and explicitly configured
  station artwork, using bounded background discovery and generation-safe textures.

### Changed
- Refined Radio in MoonDev: evenly spaced settings columns, wider volume controls,
  right-aligned seek timing and a full-width search field aligned with rescan.
  Added an isolated visual preview fixture with sample tracks and scale options.
- Radio uses the shared Akacross theme, font atlas, scale, window/cursor registry,
  notifications and keybind editor. Settings now include seven tabs.
- Existing 2.1.0 configuration remains compatible; new fields receive validated
  defaults. Legacy selected pages restore through optional shared tab flags.

### Fixed
- Embedded FLAC covers with unset picture-tag dimensions, including the Shpongle
  collection, validate against the image header instead of being rejected.
- Artwork now starts loading in-game, folder covers resolve to image files, and
  failed lookups leave Loading. Album-named cover images are discovered too.
- Artwork preview includes cache identities and images fit without scrollbars.
- Playback settings no longer overlap; volume sliders match the original mute-button height
  in Settings, Now Playing and the HUD, and sliders fit their available width.
- Radio reroutes channels opened on BASS's no-sound device to an initialized
  audible output, falling back to MoonLoader if unavailable. Playback logs now
  identify the output device and volume levels for silence diagnostics.
- Worker setup excludes MoonLoader native preload functions that cannot transfer
  to lanes, fixing station-connection and library-indexing worker creation.
- Startup playback and automatic track advancement now have separate toggles.
  Disabling startup playback no longer prevents the next song from playing;
  saved playback state no longer overrides the startup preference.
- Queued files disappear from the Library and return immediately on removal;
  normalized-path deduplication and cached searches prevent duplicate enqueues.
- Active queue/station indices follow reordering, stale connections release their
  handles, and script termination cancels pending connects and stops owned audio.
- Local FLAC decoding uses the existing official BASSFLAC plugin; Wine paths are
  normalized while station URLs remain unchanged.
- Corrupt/missing settings can recover from the staged-write backup. Native ImGui
  text arguments and clipper lifetime respect the installed binding's ABI.

