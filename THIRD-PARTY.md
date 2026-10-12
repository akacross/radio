# Third-party components

Radio itself is GPL-3.0 (see `LICENSE`). The components below
are bundled with it and keep their own licences.

## MIT-licensed

| Component | Files | Copyright |
|---|---|---|
| mimgui | `lib/akacross/mimgui/` | Copyright (c) 2018 FYP |
| cimgui | compiled into `lib/akacross/mimgui/*/cimguidx9_*.dll` | Copyright (c) 2015 Stephan Dilly |
| Dear ImGui | compiled into `lib/akacross/mimgui/*/cimguidx9_*.dll` | Copyright (c) 2014-2025 Omar Cornut |
| SAMP.Lua | `lib/samp/` | Copyright (c) 2016 FYP @ BlastHack Team |
| MoonLoader libraries | `lib/moonloader.lua`, `lib/vkeys.lua`, `lib/inicfg.lua`, `lib/sampfuncs.lua`, `lib/encoding.lua`, `lib/windows/` | Copyright (c) 2016-2019 BlastHack Team |
| LuaLanes | `lib/lanes.lua`, `lib/lanes/core.dll` | Copyright (c) 2007-2009 Asko Kauppi, 2010-2024 Benoit Germain |
| LuaFileSystem | `lib/lfs.dll` | Copyright (c) 2003-2020 Kepler Project |

Each of the above is provided under the following terms:

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## BASS

`lib/radio/bass/bass.dll` is BASS 2.4.18.3 (x86) by Un4seen Developments Ltd,
included unmodified. Radio does not load it: SA-MP loads the game folder's own
`bass.dll` first. It is copied over that file only when you ask (`/radio bass
update`, or Settings > Playback), for the next start, and the stock file is
kept as `bass.dll.bak` (`/radio bass restore` puts it back). BASS is free for
non-commercial use; its terms are in `lib/radio/bass/bass.txt`, and download
provenance and hashes in `lib/radio/bass/SOURCE.json`.

## BASS add-ons

The add-ons in `lib/radio/codecs/` are official Un4seen Developments Ltd
add-ons to BASS, included unmodified; each is free to use with BASS, and each
one's terms are in the `.txt` file of the same name. Download provenance and
hashes are in `lib/radio/codecs/SOURCE.json`.

| Add-on | File | Credits in its terms |
|---|---|---|
| BASSFLAC 2.4 | `bassflac.dll` | |
| BASSHLS 2.4 | `basshls.dll` | |
| BASSOPUS 2.4 | `bassopus.dll` | libOpus, Copyright 2001-2011 Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin, Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo |
| BASSWEBM 2.4 | `basswebm.dll` | nestegg WebM demuxer, Copyright (c) 2010 Mozilla Foundation |

## BASS_AAC

`lib/radio/codecs/bass_aac.dll` is BASS_AAC 2.4, (c) 2002-2012 Sebastian
Andersson, portions (c) 2006 M. Bakker, Nero AG; included unmodified. It is
free to use and distribute under the GPL (`lib/radio/codecs/bass_aac.txt`; the
licence text is `lib/radio/codecs/bass_aac-gpl.txt`). Commercial use needs a
licence from Nero AG, and AAC patent licensing is Via Licensing's.

## libiconv

`lib/iconv.dll` (used by `lib/encoding.lua`) contains GNU libiconv, licensed
under the GNU LGPL; see `lib/iconv/COPYING-libiconv` and the READMEs next to it.

## Font Awesome

`lib/fAwesome6.lua` (by #Northn) maps Font Awesome 6 icon names to codepoints
and embeds the Font Awesome 6.0.0 font data. Font Awesome is by Fonticons,
Inc. (https://fontawesome.com); the fonts remain under Fonticons' licence.

## Other

- `lib/akacross/carbJsonConfig.lua` is a fork of CarboneumJsonConfig by
  Corenale (kekwait.su), which builds on dkjson (David Kolf), lbase64
  (iskolbin) and ffi-reflect (Peter Cawley).
- `resource/fonts/SamsungSans-Regular.ttf` is Samsung Sans by Samsung.
- `lib/radio/native/radio_connect.dll` is built from `lib/radio/native/connect.c`
  (GPL-3.0, part of Radio).
