# Radio

A music and internet-radio player for GTA San Andreas / SA-MP 0.3.7, running
inside the game on MoonLoader. It plays your local music library and radio
stations on its own BASS channel, with a compact on-screen HUD, a full
settings window and optional hotkeys - built on the shared akacross runtime.

## Features

| Feature | Details |
|---|---|
| Stations | Add, edit, reorder and play internet radio streams (`.pls`, `.m3u` and direct URLs). Shows the station's current song and keeps a 20-title history this session, each line one click from the clipboard. |
| Music library | Scans your folders in the background and indexes title, artist, album, track number and duration without interrupting playback. Browse by album, search, sort, and play or queue any track. FLAC is supported through the bundled BASSFLAC plugin. |
| Queue | Up next list with drag ordering, Play next, shuffle, repeat (off / all / one) and an automatic-advancement toggle. |
| Now Playing | Cover art (embedded or a cover image next to the files), title, artist, seek bar with ten-second skips, and Radio's own volume and mute. |
| Resume | Local tracks resume where you left them (`config/radio-resume.json`). |
| HUD | A small rounded player with a scrolling title, progress or LIVE badge and transport buttons. It only takes the mouse while chat, settings or Move controls is open. |
| Hotkeys | Play/pause, next, previous, volume up/down and mute - unbound until you set them. |
| Output | Pick any initialized audio device for Radio's channel; if its channel ends up on BASS's silent device it moves to an audible one or falls back to MoonLoader playback. |

Radio never re-initializes BASS or changes the game's own device or volume;
it only controls its own channel.

## Commands

`/radio`, `/stations` and `/music` open and close the settings window.

## Install

Download `radio.zip` from the [latest release](https://gitlab.com/akacross/radio/-/releases)
and extract it over your `moonloader` folder, keeping the tree:

```
moonloader/
  radio.lua
  lib/radio/        the player (with its native helper and FLAC codec)
  lib/akacross/     the shared akacross runtime
  lib/...           the MoonLoader libraries it uses
  resource/fonts/   the fallback UI font
```

Put music in `moonloader/resource/audio/radio/` or add your own folders in the
Folders tab. Settings are saved in `moonloader/config/radio.ini`.

Requires MoonLoader 0.26+ (32-bit LuaJIT) and works under Wine/Proton.

## Updates

With "Check for updates" on, Radio compares `radio.txt` in this repository
with its own version and offers the newer `radio.lua`.

## Development

`lib/radio/README.md` documents the modules, the audio backend and the
threading rules. The connection helper is built from `lib/radio/native/connect.c`
with the command in `lib/radio/native/SOURCE.json`.

## License

GPL-3.0 (see `LICENSE`). Bundled third-party components keep their own
licences; see `THIRD-PARTY.md`.
