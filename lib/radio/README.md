# Radio 2.2.1

Radio by akacross is a GPL-3.0 MoonLoader music and radio player for 32-bit
LuaJIT, GTA San Andreas and SA-MP 0.3.7 on Windows or Wine/Proton. Install
`radio.lua`, the entire `lib/radio/` directory and the shared Akacross runtime.
Keep the bundled codec's separate upstream license and provenance files.

## Modules and ownership

- `radio.lua`: MoonLoader events, commands, configuration, playlist download pump,
  folder scan coroutine, updates, hotkeys, focus and server-audio suppression.
- `core.lua`: host-testable configuration validation, playlists, scanning, path
  keys, cached library filtering, queue operations and the player state machine.
  The player owns the sole adopted audio handle. Every stop, replacement and
  reload changes its generation; late completions are freed instead of played.
- `audio.lua`: BASS FFI calls, connection workers, codec registration, position,
  seeking, tag decoding and automatic MoonLoader fallback. Pending workers own
  their unadopted handles until they transfer them to the player.
- `catalog.lua`: cancellable background indexing of local title, artist, album,
  track number and duration through decode-only streams. Its session cache feeds
  the library and queue without interrupting playback.
- `artwork.lua`: bounded ID3v2 APIC/FLAC PICTURE extraction and sibling-cover
  discovery on a lane, with playback-generation checks and temporary cache cleanup.
- `native/connect.c` and its bundled x86 `radio_connect.dll`: cancellable native
  connection lifetime, so no Lua state must outlive a blocking BASS call.
- `ui.lua`: presentation on `akacross.mimgui`, `style`, `window`, `cursor`, `scale`,
  `config`, `interface`, `font_atlas`, `keybinds` and `notifications`. UI callbacks
  never manipulate native handles. Chat/log output uses `akacross.chat`.

The shared dark card/section/tab design and `0x1A2029` title bar match wanted,
vstorage, snipertoys and autobind. Trebuchet Bold at `scale.font(14)` is preferred;
Samsung Sans/default fonts are fallbacks. Font Awesome 6 solid glyphs are merged
inside the font atlas build callback, with persistent glyph ranges. Larger titles,
spacing, controls and the HUD respect the existing interface scale. Atlas rebuilds
run before drawing. The clipper is constructed lazily inside a window, reused,
and uses the actual icon-row height. Native variadic text receives preformatted
numbers to avoid LuaJIT/C vararg type mismatches. `style.tabBodies` now accepts
optional per-tab `flags` so Radio can restore its legacy selected page; callers
without flags retain the existing behavior.

## Controls

`/radio`, `/stations` and `/music` toggle the settings window.

The top **Now Playing** panel is led by the square-cropped cover, or a disc/
broadcast placeholder captioned No artwork, Loading artwork (with a sweeping bar)
or Artwork unavailable. Beside it: a kicker naming the source and its position
(`LOCAL MUSIC | 3 OF 12`), a fixed-width state pill, a large marquee title that
rests at its start before scrolling, and the artist with album or station. Below
that, seekable audio shows a slim progress track with elapsed and total times;
live streams show a pulsing LIVE badge and listening time; loading, failed and
stopped playback each get their own status line. Transport puts a large accent
play/pause button between ghost previous/next, with shuffle/repeat tinted when
on (repeat-one shows a 1 badge), then stop and ten-second skips (dimmed, never
moved, when unseekable) and volume. Everything accent-coloured follows the
**Interface → Accent** colour. Hover Failed for the last error. A station named `New station` uses its transmitted `icy-name`
underneath the title when available.

- Play/pause keeps the same channel and cursor. Stop frees it.
- Previous restarts a seekable track after more than three elapsed seconds;
  otherwise it selects the previous item. Next selects the next item.
- Drag the seek slider to preview a time; release to seek. The small arrow buttons
  skip backward/forward ten seconds. Times use `m:ss` or `h:mm:ss` above an hour.
- Shuffle follows a shuffled order without repeating a track until its cycle is
  exhausted. Previous/Next can retrace that order. Repeat cycles **off → all →
  one**. All wraps; off ends at the last track; one repeats the current item on
  automatic end detection. Manual Next still changes tracks. **Automatically play
  next** controls natural advancement and defaults on.
- Radio comes back the way it was left, on startup and on Reload settings: if it
  was playing, the last station or local track plays again; if it was paused, that
  source opens paused (local music at its resume point); if it was stopped, or a
  track ended without advancing, it stays stopped. A fresh install starts stopped.
- Local music saves its resume position per normalized file path, in its own file
  separate from the settings. Replaying a saved track resumes it, and a restored
  music session picks the last played local track at its resume point.
  Checkpoints are stored in `config/radio/resume.json`; radio streams are not
  checkpointed.
- Volume controls Radio's channel only. The mute icon remembers the selected
  volume; unmute restores it. Hover the slider and use the wheel for 5% steps.
  Changing volume while muted updates the remembered level.
- 100% plays at full scale, the same level as other players such as VLC. SA-MP
  sets BASS's shared stream volume (`BASS_CONFIG_GVOL_STREAM`) from the game's
  radio slider and BASS scales every stream by it (13% on one install), so Radio
  divides that factor back out on its own channel and follows the slider when it
  moves; the shared setting other streams use is never changed. `GAIN` in
  `audio.lua` (default 1) scales the whole range. Volume can be boosted to 150%. The slider's tinted last third is the boost zone;
  there the grab and readout change, and the extra amplification can distort. Crossing above 100% shows one
  warning; it shows again only after volume returns to 100% or lower. Wheel and
  hotkey steps stop at 100% before going over. A boost already saved in the
  settings does not warn on load. MoonLoader fallback playback stays at 100%.

Tabs:

- **Now Playing:** the last 20 received radio titles this session, newest first,
  with timestamps and individual clipboard buttons. Track announcements can be
  disabled independently of this history.
- **Stations:** play, name/current song, edit and delete controls. Name, stream URL
  and optional artwork path/HTTP(S) URL open only when editing. Double-click a row
  to play. Drag its grip onto another row to reorder; the active station follows
  the same object.
- **Library:** album sidebar, title/artist/album/filename search, Album/Artist/Title
  ordering and available/total counts. Two-line rows show title, artist, album,
  format and known duration. Play selection and Add all respect the selected
  album, search and order. Each row offers Play now, Add and Play next; double-click
  inserts after the current queue item and starts playback. Paths appear in
  tooltips; duplicate filenames in different folders remain distinct. Large track
  lists use a clipper. Rescan refreshes discoveries and background tag indexing.
- **Queue:** an Up next panel with an automatic-advancement toggle, numbered
  title/artist/album rows, known durations, current-track highlight, removal,
  double-click playback and drag ordering. Clear requires a second click within
  three seconds. Shuffle queue changes its physical order while keeping the
  active item selected. The header totals durations from background indexing or
  playback and labels partial totals as known. Totals are cached until the queue
  or metadata changes; unknown durations are not scanned/opened on the game thread.
- **Folders:** add/edit/remove folders. Sync replaces discoveries; Merge adds
  discoveries. Clear library removes discoveries without deleting files or the
  queue. Discovery yields regularly and skips symlinks.
- **Settings:** active backend, Automatically play next, HUD, title announcements, NoRadio,
  volume, updates and optional hotkeys.
- **Interface:** the window's UI scale and Apply; the **Player scale** (the
  on-screen player's own size: the resolution factor times this slider, never
  the UI scale - its own font face, re-baked when the drag ends); the Accent
  colour (with a reset arrow once changed) that Radio's window, player and HUD
  are themed from, the way autobind exposes its accent; **Player > Controls**,
  below or above the title. Above, the player is anchored at its bottom-left
  corner and grows upward; switching moves the saved anchor so it does not jump.
  The player moves and resizes in the layout edit (Interface tab > Layout: Edit
  layout for Radio, Edit all mods, or `/layout`): drag it from anywhere that is
  not a control (a grip glyph shows it), scroll over it to set the Player scale;
  its position is saved in `radio.imgui.pos`. While the settings window is open
  or the layout is edited the player shows even with Show controls off, with
  sample lines ("Station name", "Artist - Song title") when nothing is loaded.
  **Player > Match refresh rate** (off by default): the player, and the
  settings window while it sits open, redraw at the monitor's refresh rate
  instead of 30 times a second, so the scrolling title and the progress bar
  move smoothly on a fast screen.

Every list (stations, library, albums, queue, history) uses one row layout:
icons and text centred on the row, a title with a muted detail line, format and
duration or counts on the right, and row actions pinned to the right edge. The
playing or selected row gets a soft accent wash with an edge marker. Toolbars put
the summary on the left and their icon actions on the right; empty lists explain
what to do next; the footer leads with Save and keeps Close at the right.

Queued paths are hidden from the Library immediately; removal makes them
available again. Keys replace backslashes with slashes, remove trailing slashes
and lowercase the full path, exactly as the scanner does. The discovery list
stays intact. Membership and album groups rebuild on library, queue or metadata
changes; search results are cached by query, album and sort order. Enqueue deduplicates
against the same keys, including Add all and Play next.

The rounded translucent HUD is two short lines: the source glyph and marquee
title, then a state glyph, LIVE for stations and the artist or station, with a
thin accent progress bar under seekable tracks. Small transport buttons appear
in interactive mode; hovering shows mute and volume, which stay up while held. It accepts input only while chat or the
settings window is open, or the layout is edited; volume/mute appear on hover in that mode. During normal
play it has no mouse input and leaves the game cursor alone. Pause menu,
scoreboard, hidden chat display and held F10 suppress it as before. Shared window
layering, cursor ownership and Escape handling remain in use.

Hotkeys are unbound by default. In Settings, click a binding and press a key or
modifier chord; the shared editor also supports mouse buttons. The actions are
play/pause, next, previous, volume up/down (5%) and mute. Chat input, dialogs,
pause menu, text editing and active key capture suppress playback hotkeys.
Repeated keydown messages do not retrigger an action.

## Audio backend and metadata

Radio opens the already-loaded game `bass.dll` with `ffi.load` and uses
`BASS_StreamCreateFile`/`BASS_StreamCreateURL` directly. Its channel has independent
`BASS_ATTRIB_VOL`, play, pause, stop and release calls. It never calls `BASS_Init`,
`BASS_Free`, changes the game device, replaces `bass.dll` or modifies global BASS
volume/network settings. Before adopting a playback stream, it checks that the
channel belongs to an enabled, initialized audible device. A channel on BASS's
no-sound device is moved to an already initialized output (preferring the default);
if none is usable, it is freed and MoonLoader playback is tried. This does not
initialize a device or move other mods' channels. Playback logs include device,
channel volume and shared stream volume in `logs/akacross.log` to diagnose silent
output. The mod does not override a shared mute/volume setting.
Position/length are queried in bytes and converted to
seconds; seeking converts seconds back to bytes. Stopped channels trigger the
automatic-advancement path. Local files and finite-length remote streams can be
sought; unbounded streams display LIVE.

Remote connects are coordinated by `lanes`, with the blocking BASS call hosted
by the small bundled `native/radio_connect.dll`. This uses the same process-wide
BASS instance and selects the originating thread's device on its private thread.
No Lua callbacks run on a BASS thread. The native helper holds its own module and
BASS references while connecting; it does not initialize or free the device.
Workers receive only `package.path` and `package.cpath`, rather than copying
MoonLoader's native `package.preload` functions, which cannot transfer to a lane.
This applies to both station connections and library indexing.
A lane polls the helper without blocking and hands the numeric HSTREAM through a
Linda queue. Receipt transfers ownership once and acknowledges the producer.
Cancellation drains unclaimed results; lane finalizers free any untransferred
stream and cancel the native job.

This extra lifetime boundary is necessary: `BASS_StreamCancel` only signals
cancellation. In the installed BASS/Wine version, a stalled server can keep the
native call waiting until its socket timeout, even after that signal. Terminating
a lane inside that call would bypass BASS cleanup. Instead, cancelling/reloading
Radio immediately releases its Lua-side work and owned channels. An in-flight
native request may finish afterward; the helper frees any late channel without
playing it, drops its BASS reference and unloads itself safely. The game thread
never waits for that retired connection. A stalled-server probe verified Lua
shutdown within a few milliseconds and complete native cleanup after the network wait.

If lanes, the bundled helper or the required BASS exports are unavailable, the
connect runs synchronously and can stall the game until BASS returns. This is logged. If the DLL or direct stream
cannot be opened, Radio automatically tries MoonLoader `loadAudioStream`; that
fallback can also block while connecting. **Settings → Backend** identifies
`BASS` versus `MoonLoader fallback`. The fallback retains transport and volume but
cannot expose tags or a seek cursor. The helper requests a five-second connect
timeout only on its private thread (`BASS_CONFIG_THREAD | BASS_CONFIG_NET_TIMEOUT`)
and resets that override afterward. Older BASS versions that reject the thread
flag retain their existing timeout; the global timeout is never changed. A failed
source reports its BASS error; it does not endlessly autoplay broken sources.

The official x86 BASS add-ons in `codecs/` are registered through
`BASS_PluginLoad` before streams open, so file and URL streams both use them:
`bassflac.dll` (FLAC), `bassopus.dll` (Opus), `bass_aac.dll` (AAC/MP4 through
FAAD2; Windows 7+ also decodes these itself, so it matters most under Wine),
`basshls.dll` (HLS) and `basswebm.dll` (WebM/Matroska, using BASSOPUS for Opus
tracks). An already-registered decoder is accepted on script reload, and a missing
optional add-on is logged and skipped. Registration remains process-wide until the
game exits. **Settings** lists the extra formats that loaded. See
`codecs/SOURCE.json` for versions, download URLs and SHA-256 hashes, and each
add-on's `.txt` for its licence. BASSOPUS, BASSHLS and BASSWEBM are free to use
with BASS. BASS_AAC is distributed under the GPL (`bass_aac-gpl.txt`, GPLv2)
without source in its package, and AAC patent licensing applies; review that
before redistributing it. Recognized file extensions are MP3, MP4, WAV, M4A,
FLAC, M4R, OGG, OPUS, WEBM, MKA, MP2, AMR, WMA, AAC and AIFF; recognition alone
does not guarantee decoder support. MP4/iTunes tags are read like Ogg comments.
Local Windows/Wine paths are converted to backslashes. Use a Wine-visible path
such as `Z:\mnt\data\Music` for `/mnt/data/Music`; URLs are passed byte-for-byte.

The existing 500 ms player poll reads Shoutcast/ICY `StreamTitle`, Icecast/Ogg
TITLE/ARTIST and `icy-name` from ICY/HTTP headers. Stream titles of the form
`Artist - Title` are split. Local metadata reads ID3v2 (including UTF-16 text),
ID3v1 and Ogg comments, then falls back to the filename without its extension.
Local tags are cached. Valid UTF-8 is kept; other metadata is converted from
CP1251 with `encoding` before display. Changed radio titles (including artist
changes) update the history and call the existing notification API when enabled.

After a folder scan, a separate lane indexes local files and queued local tracks
with decode-only BASS streams, including FLAC through the existing plugin. Each
probe is freed without playing audio or changing volume. Batches are adopted on
game ticks; rescans cancel the old job. Title, artist, album/album artist, disc,
track number and duration are cached for the session. Albums are grouped by
folder; mixed artists display Various artists. Missing tags fall back to cleaned
filenames and parent-folder names. If indexing is unavailable, browsing keeps
working with those fallbacks and displays the indexing error.

Artwork discovery is independent from audio ownership. For local tracks, a
background lane checks bounded ID3v2 APIC and FLAC PICTURE blocks, preferring
picture type 3 (front cover), then looks beside the audio for `cover.jpg`,
`cover.jpeg`, `cover.png`, `folder.jpg`, `folder.jpeg`, `folder.png`, `front.jpg`,
`front.jpeg` or `front.png`. Embedded data is limited to 8 MiB of scanned tags;
decoded image files are limited to 5 MiB, 4096 pixels per side and 12 million
pixels. Corrupt and unsupported images fall back to the source icon. The renderer
uses the shared asynchronous texture loader; file reads happen on a lane, and so
does decoding (2.2.1, `decode`: WIC decodes the JPEG/PNG and box-filters it to 256 px,
or 512 at large UI scales, handed over as a DDS - D3DX decoding it on the render
thread took ~157 ms per new cover). D3D texture creation/release stays on the ImGui
render callback and takes under a millisecond. At most one current
artwork texture is retained, and source changes discard old-generation results.
Original audio and image files are never rewritten.

Stations may optionally include an `artwork` string containing a local image path
or an explicit HTTP(S) image URL, for example:

```json
{"station":"https://radio.example/live","name":"Example FM","artwork":"https://radio.example/logo.png"}
```

The URL is used exactly as configured; Radio does not infer artwork URLs from
station names or `StreamTitle`. Downloads time out after 30 seconds and retained
images are limited to 5 MiB. Existing station records remain compatible because
`artwork` is optional.

BASS reference: [URL creation](https://www.un4seen.com/doc/bass/BASS_StreamCreateURL.html),
[connection cancellation](https://www.un4seen.com/doc/bass/BASS_StreamCancel.html),
[thread device selection](https://www.un4seen.com/doc/bass/BASS_SetDevice.html),
[thread timeout](https://www.un4seen.com/doc/bass/BASS_CONFIG_NET_TIMEOUT.html),
[tags](https://www.un4seen.com/doc/bass/BASS_ChannelGetTags.html).

## Configuration and compatibility

Settings live in the shared `akacross.config` set `config/radio/`:
`settings.json` (everything below), `interface.json` (UI scale, settings-window
position, accent), `keybinds.json` (the hotkeys, moved once from `settings.json`
by layout 2), `update.json` (the shared release) and `resume.json` (music
resume points). On the first run
without them, Radio 2.2's `config/radio.ini` and `config/radio-resume.json` (or
their `.bak`) are migrated into it with their queue, stations, folders and
preferences intact; the old files are left as they were. New fields are type checked:

| Field | Default | Meaning |
| --- | --- | --- |
| `player.stop`, `player.pause_play` | stopped | The last playback state, restored on startup and Reload |
| `player.last_kind` | `"radio"` | The last source (`"radio"` or `"music"`); older files infer it from the tab |
| `player.advance` | `true` | Automatically play the next item when playback ends |
| `player.background_play` | `false` | Keep playback and automatic advancement active while the game is unfocused |
| `player.muted` | `false` | Mute without overwriting `player.volume` |
| `player.announce` | `true` | Notifications on changed radio titles |
| `player.repeat_mode` | `"all"` | `"off"`, `"all"`, or `"one"` |
| `player.shuffle` | `false` | Shuffled playback order |
| `hotkeys` (`keybinds.json`) | six unbound records, plus Menu | `play_pause`, `next`, `previous`, `volume_up`, `volume_down`, `mute` |

Each hotkey record contains `Keys` (up to four virtual-key numbers), `Types`
(held modifiers followed by `KeyPressed`) and boolean `enabled` (default true).
For example, Ctrl+M mute is `{"Keys":[17,77],"Types":["KeyDown","KeyPressed"],"enabled":true}`.
`player.volume` is the slider level, clamped 0–1.5 (1 is 100%, above is boost);
the BASS channel plays it at `GAIN` times that level. The old `player.autoplay`
toggle is gone: the saved `stop`/`pause_play` state decides what comes back. A
missing `player.advance` defaults on. Session history, search text,
shuffle history, decoded tags and learned durations are not persisted.

`player.music_player` retains its 1–4 values: Stations=1, Library=2, Queue=3,
Folders=4. It restores those pages in the expanded tab layout; Now Playing,
Settings and Interface leave the legacy value unchanged. It selects radio versus
music for initial playback. Once playing, transport follows the playing source
regardless of which tab is open. The persisted `musicid`/`stationid` and player
index follow the active item through reordering.

Saving goes through the shared runtime (`akacross.config` 0.3.0 over the
`carbJsonConfig` fork 0.1.2), so it behaves like every other akacross mod: a save
writes `<file>.tmp`, keeps the previous file as `<file>.bak` and then moves the
new one into place; a missing, empty or corrupt file loads from its `.bak`. Saved
lists replace the defaults through each entry's clear hook. Settings and interface
preferences save themselves through the set's dirty saving: about once a second
it compares what a save would write with what was last loaded or saved, and
writes two seconds after changes stop, from any source (controls, playback, queue
edits, hotkeys, drag and drop). Pending changes are written on unload and before
an update; Save writes immediately. Resume points save on their own five-second
schedule. A file that cannot be read even from its `.bak` is never written over:
Radio says so, keeps defaults for the session and leaves the file for you to fix
or delete. The old `autosave` setting is gone. Save/Reload/Reset cover settings
and interface preferences.

The NoRadio patch at 5159328 retains its expected-instruction check and restores
only Radio's owned change on unload. SA-MP server audio is blocked while Radio
owns a channel or is loading, including background BASS connections. Focus loss
pauses playback by default; focus gain resumes only playback paused by focus loss.
Enable **Settings → Background play** to keep audio and automatic track advancement
active while unfocused, including stations that finish connecting after alt-tab.
Changing this option immediately reconciles a focus-induced pause. Manual pause
stays paused.

While GTA's window is in the background its main loop only sleeps (the WinMain
check at 0x748A89), so Radio's own end-of-track check stops with it; so does the
pause menu's frozen script thread. A background lane therefore watches local
music: it holds the next tracks precomputed under the current repeat and shuffle
rules, and only when the game thread's heartbeat has been silent for 1.5 seconds
and the current track has ended does it start the next file itself, on the same
output device and volume. On waking, Radio adopts the stream that is playing and
carries on as normal. A `busy` flag plus a heartbeat re-check means the game and
the lane can never both start a track. The lane frees only streams it created
(including on unload); it never touches the stream the game owns. Radio stations
and MoonLoader fallback playback are not covered. Up to 200 upcoming tracks are
covered per hand-off. Shutdown disables rendering/cursor ownership, cancels pending
work, releases playback and restores NoRadio.

Updates use the shared `akacross.updater` against
`https://gitlab.com/akacross/radio/-/raw/main/` (`radio.txt`, then `radio.lua`): the
new script is staged, must parse, and only then replaces the live one, with
pending settings and resume points written first. Radio has no update prompt, so a
newer version found by Check for updates or Auto-update installs straight away.
Playlist downloads use the existing 30-second download timeout;
this does not change BASS configuration. Install the matching module directory
when deploying this release. PLS and ordinary M3U/M3U8 playlists resolve nested
stream URLs. An HLS playlist (one with `#EXT-X-` tags, media or master) is a stream
itself: its URL is opened directly and BASSHLS plays it.

## Verification

From the MoonLoader directory:

```sh
luajit lib/radio/test/core_test.lua
luajit lib/radio/test/audio_test.lua
luajit lib/radio/test/entry_test.lua
luajit lib/radio/test/artwork_test.lua
luajit lib/akacross/test/runtime_reuse_test.lua
luajit lib/akacross/test/style_test.lua
```

The tests cover legacy/new config validation, artwork parsing/front-cover choice/
sidecar fallback, stale texture-read cancellation, queue filtering and deduplication,
independent startup/advancement combinations, metadata search and album ordering,
repeat/shuffle/reordering, previous/seek behavior, native handle ownership,
metadata/encoding, fallback, generation cancellation, focus, save/reload,
notifications, hotkey guards, UI callbacks, installed ImGui exports, lazy clipping,
font rebuild timing and cursor teardown. They use mocks and do not launch GTA.

Native checks during development used the installation's 32-bit `lua51.dll`,
`bass.dll`, `lanes/core.dll`, `radio_connect.dll` and `mimgui/cimguidx9.dll` in the game's Proton prefix.
A generated MP3 and a FLAC from `/mnt/data/Music` both opened, returned title/artist
and duration, sought to ten seconds and passed muted play/pause/resume/release.
Background indexing read album tags while playback continued. Seeking the MP3
near its end advanced to the FLAC with startup playback disabled and automatic
advancement enabled; native handle counts returned to their baseline afterward.
A local HTTP MP3 passed worker delivery and cancellation. A server that withheld
headers verified cleanup after the requesting Lua state was destroyed. The installed ImGui DLL
also built the merged icon font and rendered transport/clipper frames. These
standalone checks do not establish behavior inside a running SA-MP session.

In-game verification still required:

1. Play each default station; confirm current title/artist and subsequent song
   changes, announcements and history/copy. A station may be unavailable upstream.
2. Play a local MP3 and FLAC; drag/release the seek bar, use both ten-second buttons,
   test Previous at/beyond three seconds and end-of-track repeat/shuffle/autoplay.
3. Adjust Radio volume/mute, GTA radio/SFX sliders and another mod's audio; confirm
   Radio's direct BASS channel and the other audio retain independent levels.
4. Queue a library file, confirm it disappears, remove it, confirm it returns;
   test album selection, title/artist search, Play selection, filtered Add all,
   Play next, row double-clicks, drag ordering and clear
   confirmation with the active track preserved where appropriate.
5. Alt-tab during playback and return; repeat with manually paused playback.
6. Test passive versus interactive HUD, marquee, hover volume, scale, movement,
   Escape, chat/dialog hotkey guards and all existing hide conditions.
7. Reload mid-playback and while a station connects; confirm no old audio continues.
8. Enable Background play and alt-tab: audio and automatic advancement continue.
   Disable it: focus loss pauses playback again. Manual pauses remain paused.
9. Quit while playing, paused and stopped in turn: each comes back the same way.
   With Automatically play next on, a queued track that ends plays the next; with
   it off, playback ends without advancing and the next launch stays stopped.

`test/flac_probe.c` remains the optional standalone x86 decoder diagnostic.
It initializes only its own test process, compares FLAC decoding before/after
plugin registration and decodes a PCM buffer without launching the game. Its
`BASS_Init` is deliberately absent from the mod itself.

## MoonDev visual preview

`test/ui_preview.lua` renders the real Radio UI in MoonDev with sample metadata,
in-memory settings and no audio. It never reads or saves your Radio configuration.
Run from the MoonLoader directory, substituting your MoonDev checkout path:

```sh
MOONDEV_ML_DIR="$PWD" /path/to/moondev/moondev "$PWD/lib/radio/test/ui_preview.lua"
```

`RADIO_PREVIEW_TAB=settings|library|queue|stations` chooses the initial tab;
`RADIO_PREVIEW_KIND=radio` shows a live station; `RADIO_PREVIEW_STATE=paused|
loading|failed|stopped` shows that player state; `RADIO_PREVIEW_HUD=1` shows the
HUD, `RADIO_PREVIEW_MENU=0` leaves the settings window closed and
`RADIO_PREVIEW_ACCENT=3ACFDE` previews an accent; `RADIO_PREVIEW_EMPTY=1` empties
every list to show the empty states;
`RADIO_PREVIEW_SCALE=0.9` chooses the interface scale. Set
`RADIO_PREVIEW_ARTWORK=present|missing|loading|invalid` to inspect the real texture,
fallback, loading and decode-failure states. MoonDev's
`MOONDEV_MAX_FRAMES=60 MOONDEV_SCREENSHOT=/tmp/radio.ppm` captures a preview.
Settings were visually checked at scales 0.9 and 1.2, and populated Library/Queue
at 0.9. Settings use two evenly spaced columns, seek time aligns to the available
right edge, volume sliders retain full-size mute buttons, and library search
fills the row at the same height as the rescan button. Artwork previews should
also be checked at scales 0.9 and 1.2 with a long title. This verifies desktop
layout, not in-game audio or input behavior.

## Native helper build and diagnostic

The included helper is built from the included GPL source; it imports only
`KERNEL32.dll`, with no new C runtime dependency. `native/SOURCE.json` records the
compiler, build command and source/binary SHA-256 hashes. Rebuild from MoonLoader
with a 32-bit MinGW compiler:

```sh
i686-w64-mingw32-gcc -std=c11 -O2 -Wall -Wextra -Wno-cast-function-type \
  -shared -nostdlib -Wl,--entry,_DllMain@12,--kill-at,--no-insert-timestamp \
  lib/radio/native/connect.c -lkernel32 -o lib/radio/native/radio_connect.dll
```

`test/native_runner.c` and `test/native_probe.lua` reproduce the native audio
checks in a separate Windows process; neither runs inside GTA. Build the runner:

```sh
i686-w64-mingw32-gcc -std=c11 -O2 -Wall -Wextra \
  lib/radio/test/native_runner.c -o /tmp/radio_native_runner.exe
```

Run the executable with five Windows-path arguments: game directory, MoonLoader
directory, `lib/radio/test/native_probe.lua`, an MP3 and a FLAC. Choose tagged files
longer than ten seconds. Under Wine use the game's prefix and Wine/Proton binary.
The probe initializes only its own audio device and plays with channel volume zero.
Optional environment variables `RADIO_PROBE_URL` and `RADIO_PROBE_SLOW_URL` enable
worker delivery and stalled-connect shutdown tests. The first should serve a
finite supported audio file; the second should deliberately withhold HTTP headers.
The runner closes Lua first, then checks the helper's pending-job count until all
retired requests finish and verifies that the BASS handle count returns to its
initial value. That final wait belongs only to the standalone test.

## Artwork and output fixes

The artwork loader now waits on the UI's actual initialized state. Folder-cover
results carry the image path rather than the audio path, and failed lookups retain
the player generation so Loading ends correctly. Lookup also checks front covers
in covers/scans and up to 16 album-named JPG/PNG candidates from a bounded folder
listing, including the `00-*.jpg` covers in the Rabbit in the Moon collection.
The artwork panel fits its image inside the available area without scrollbars.

Settings → Audio output lists BASS output devices; Refresh rescans them. Available
means enabled: SA-MP initializes only BASS's virtual "Default" device (labelled as
following the system output - switching outputs in the desktop moves it), so a
chosen real device is initialized on demand (`BASS_Init`), and the game thread's
current BASS device is put back at once so SA-MP's own streams stay on Default
(2.2.1; before, every real device read as unavailable). Selection moves only
Radio's direct BASS channel, preserving its position, volume and play/pause state.
`player.output_device` stores the device driver identifier (name fallback); an empty
string selects Automatic. Save retains the preference. Future channels apply it;
unavailable saved devices leave playback on its usable output and log a warning.
MoonLoader fallback cannot switch output through this control. Only disabled or
disconnected outputs are shown as unavailable. Radio never calls BASS_Free: a
device it initialized stays open until the game exits.

**SA-MP's own BASS.** samp.dll imports `bass.dll` from the game folder and loads
it before any script runs; stock SA-MP ships BASS 2.4.7.0 (2010). All five add-ons
load on it, but BASSHLS and BASSWEBM recommend 2.4.13 or later. Radio carries the
current official BASS (2.4.18.3, `lib/radio/bass/`, licence `bass.txt`, hashes in
`SOURCE.json`) and installs it over the game's only when you ask:
`/radio bass` shows the version SA-MP runs and what is available,
`/radio bass update` (or Settings > Playback > Update) replaces the game's
`bass.dll` for the next start and keeps the stock file as `bass.dll.bak`, and
`/radio bass restore` puts it back. A loaded DLL cannot be overwritten, only
renamed, so nothing changes until the game restarts. Radio says once per outdated
version that an update exists. The logic is the shared `akacross.bass`.

Regression checks cover in-game texture readiness, cover paths, failed lookup
generations, output selection and preference validation. A standalone Wine probe
resolved the actual album-named cover and exercised native channel selection;
MoonDev rendered that cover and the selector. These checks do not replace in-game
verification of audible output. `RADIO_PREVIEW_IMAGE` can point the preview at an
actual cover image; preview artwork now includes the identity needed by the cache.

Embedded Shpongle FLAC covers with zero-valued PICTURE width/height fields now
use the bounded JPEG/PNG header dimensions. Embedded images retain priority over
folder files. The real Schmaltz Herring FLAC passed the Wine extraction worker.
