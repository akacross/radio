# Changelog

## 2.2.8 - 2026-12-25

Radio also runs in ReSAMP, the 64-bit game. On 32-bit it behaves as before.

- **One release for both games.** The 64-bit files are downloaded and repaired in ReSAMP, the 32-bit files in the normal game.
- **NoRadio in ReSAMP** keeps the vehicle radio off by tuning it off, since the 32-bit patch does not apply there.
- **Built on shared runtime 1.5.0.**

## 2.2.7 - 2026-11-29

Radio now updates from akacross's own server. It behaves as before.

- **Updates and repairs come from updates.akacross.com** instead of GitLab, which kept refusing players with rate limits. If that server is down, the same files come from this GitHub repository.
- **Built on shared runtime 1.4.0**, which brings that fallback to every akacross mod.
- **Manifest.** Every file is pinned to v2.2.7 and the runtime files to runtime v1.4.0, with hashes, so a modified or missing file is repaired from the release.

## 2.2.6 - 2026-11-29

Built on shared runtime 1.3.0. Radio behaves as before.

- **Interface code on the Dear ImGui 1.93.1 API.** `/radio` runs on whichever mimgui build you picked (1.72 by default) through the runtime's compatibility layer.
- **Shared runtime 1.3.0.** Updates and downloads go through the runtime's built-in HTTPS client.
- **Manifest.** Every file is pinned to v2.2.6 and the runtime files to runtime v1.3.0, with hashes, so a modified or missing file is repaired from the release.

## 2.2.3 - 2026-10-16

Shared-runtime catch-up: the player and its menus hide under open.mp launcher 1.7's in-game server browser too, and the player costs less per frame.

- **The player and the settings window hide while open.mp's in-game server browser (F9) is open, with open.mp launcher 1.7 too.** The launcher's updated client was not recognised, so they drew over the browser again. Without open.mp nothing changes.
- **Uses a little less time per frame while it is on screen**: the game's chat, dialog and pause state is checked up to ten times a second instead of every frame, and still every frame while a menu is open.

## 2.2.2 - 2026-10-14

Shared-runtime catch-up: the player and its menus stay out of the way of open.mp's in-game server browser.

- **The player and the settings window hide while open.mp's in-game server browser (F9) is open**, instead of drawing over it, and come back when the browser closes. Without open.mp nothing changes.

## 2.2.1 - 2026-10-11

The player has its own size and moves while you edit the layout, cover art loads in the background, and SA-MP's audio library can be updated on request.

- A missing or damaged file is repaired from this version's own copy, never a newer one. A missing library used to stop it with an error.
- Hotkeys move to keybinds.json (yours are carried over) and work with mouse buttons.
- `/radio log` chooses what reaches chat.
- No Radio and autobind's No Radio no longer undo each other.
- A Menu key you can bind to open this window (unbound by default).
- **Updates are offered, never installed on their own**: Interface tab > Updates shows what an update would download, and `/radio update` installs it. Checking at startup is off by default.
- Cover art appears without a hitch: it is decoded in the background instead of pausing the game for a moment on every new cover.
- Every enabled audio output can be chosen in Settings > Audio output, not only Default; Default follows your system output.
- SA-MP's audio library can be updated from the 2010 version it ships: `/radio bass` shows it, `/radio bass update` installs the current one for your next start, `/radio bass restore` undoes it. Nothing changes unless you ask.
- The settings window costs less to keep open: library and queue rows are no longer rebuilt every frame.
- Menus and on-screen panels redraw only when something changes or you use them, which leaves more frames for the game; `/perf` shows what every akacross mod costs per frame.
- A key you have just bound no longer fires on the same press that bound it.
- Closing the game no longer releases graphics objects into a device that is shutting down (a crash on exit).
- The on-screen player moves and resizes only while you edit the layout (Interface tab > Edit layout for this mod, Edit all mods for every mod at once, or `/layout`): drag to move, scroll over it to resize, Escape or Done to finish.
- While the settings window is open or you edit the layout, the player shows even with Show controls off, with sample lines when nothing is loaded.
- Interface > Player > Match refresh rate (off by default): the player and the open menu redraw at your monitor's refresh rate instead of 30 times a second, so the scrolling title moves smoothly on a faster screen.
- The player has its own size: Interface tab > Player scale, apart from the window's UI scale.
- Its play and volume controls can sit above the title (Interface tab > Player > Controls); the player then grows upward, for one near the bottom of the screen.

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

