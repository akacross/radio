-- SPDX-License-Identifier: GPL-3.0-only
-- Use the game's existing BASS device. Never initialize/free it or change its config.
local ffi = require 'ffi'
-- Slider level 1 (100%) plays the BASS channel at GAIN times full scale (1 matches
-- other players such as VLC); the 150% boost is 1.5 x GAIN.
local M = {GAIN = 1}

--[[
    The non-Lua files Radio ships (lib/akacross/test/manifest.lua reads this
    table): the BASS add-ons BASS_PluginLoad takes from codecs/, the native
    connect helper, the BASS the player may install over SA-MP's own
    (akacross.bass), and every licence and SOURCE record beside them. Without
    it the release list held only Lua - a sync would have removed bassflac.dll
    and the helper from the clone, and never shipped the newer add-ons.
]]
local SHIPS = {
    'radio/README.md',
    'radio/codecs/SOURCE.json',
    'radio/codecs/bassflac.dll', 'radio/codecs/bassflac.txt',
    'radio/codecs/bass_aac.dll', 'radio/codecs/bass_aac.txt', 'radio/codecs/bass_aac-gpl.txt',
    'radio/codecs/basshls.dll', 'radio/codecs/basshls.txt',
    'radio/codecs/bassopus.dll', 'radio/codecs/bassopus.txt',
    'radio/codecs/basswebm.dll', 'radio/codecs/basswebm.txt',
    'radio/native/SOURCE.json', 'radio/native/connect.c', 'radio/native/radio_connect.dll',
    'radio/bass/SOURCE.json', 'radio/bass/bass.dll', 'radio/bass/bass.txt',
}
M.SHIPS = SHIPS

--[[
    SA-MP sets BASS's shared stream volume (BASS_CONFIG_GVOL_STREAM, 0-10000) from
    the game's radio slider - 1312 on one install - and BASS multiplies every
    stream by it, so Radio at 100% played at about 13% and GAIN could not reach
    normal loudness. Radio divides that factor back out on its own channel only:
    the shared setting, which other streams and mods rely on, is never changed.
    The floor keeps a muted game radio (0) from asking for unbounded gain; the
    product is still silent then.
]]
local function sharedScale(bass)
    local value = tonumber(bass.BASS_GetConfig(5)) or 10000
    return math.max(0.01, math.min(1, value / 10000))
end
M.sharedScale = sharedScale
-- Optional decoders beside BASSFLAC, from the same codecs folder. The plugin system
-- makes BASS_StreamCreateFile/URL use them; a missing file only leaves that format out.
M.ADDONS = {{file = 'bassopus', label = 'Opus'}, {file = 'bass_aac', label = 'AAC'},
    {file = 'basshls', label = 'HLS'}, {file = 'basswebm', label = 'WebM'}}
local CDEF = [[
unsigned int __stdcall BASS_PluginLoad(const char *, unsigned int);
int __stdcall BASS_ErrorGetCode(void);
unsigned int __stdcall BASS_GetDevice(void);
int __stdcall BASS_Init(int, unsigned int, unsigned int, void *, void *);
int __stdcall BASS_SetDevice(unsigned int);
typedef struct { const char *name; const char *driver; unsigned int flags; } RADIO_DEVICEINFO;
int __stdcall BASS_GetDeviceInfo(unsigned int, RADIO_DEVICEINFO *);
unsigned int __stdcall BASS_ChannelGetDevice(unsigned int);
int __stdcall BASS_ChannelSetDevice(unsigned int, unsigned int);
int __stdcall BASS_ChannelGetAttribute(unsigned int, unsigned int, float *);
unsigned int __stdcall BASS_GetConfig(unsigned int);
float __stdcall BASS_GetVolume(void);
unsigned int __stdcall BASS_StreamCreateFile(int, const void *, uint64_t, uint64_t, unsigned int);
unsigned int __stdcall BASS_StreamCreateURL(const char *, unsigned int, unsigned int, void *, void *);
int __stdcall BASS_StreamCancel(void *);
int __stdcall BASS_StreamFree(unsigned int);
int __stdcall BASS_ChannelPlay(unsigned int, int);
int __stdcall BASS_ChannelPause(unsigned int);
int __stdcall BASS_ChannelStop(unsigned int);
unsigned int __stdcall BASS_ChannelIsActive(unsigned int);
int __stdcall BASS_ChannelSetAttribute(unsigned int, unsigned int, float);
uint64_t __stdcall BASS_ChannelGetLength(unsigned int, unsigned int);
uint64_t __stdcall BASS_ChannelGetPosition(unsigned int, unsigned int);
double __stdcall BASS_ChannelBytes2Seconds(unsigned int, uint64_t);
uint64_t __stdcall BASS_ChannelSeconds2Bytes(unsigned int, double);
int __stdcall BASS_ChannelSetPosition(unsigned int, uint64_t, unsigned int);
const char *__stdcall BASS_ChannelGetTags(unsigned int, unsigned int);
void *__stdcall RadioConnectStart(const char *, const char *, unsigned int);
int __stdcall RadioConnectPoll(void *, unsigned int *, int *);
void __stdcall RadioConnectRelease(void *);
]]
ffi.cdef(CDEF)
local ERRORS = {[2] = 'file could not be opened', [3] = 'audio driver unavailable', [8] = 'audio backend is not initialized',
    [20] = 'invalid audio parameters', [32] = 'network unavailable', [40] = 'connection timed out',
    [41] = 'unsupported audio format', [44] = 'required codec is unavailable', [46] = 'connection cancelled'}
local function errorText(code) return ('BASS error %d: %s'):format(code or -1, ERRORS[code] or 'audio stream could not be opened') end
local function remote(source) return source:lower():match('^https?://') ~= nil end
local function clean(s) return (s or ''):gsub('%z.*$', ''):match('^%s*(.-)%s*$') end
local function integer(s, sync)
    local n = 0
    for i = 1, #s do local b = s:byte(i); n = n * (sync and 128 or 256) + (sync and b % 128 or b) end
    return n
end
local function utf8char(n)
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), 128 + n % 64) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), 128 + math.floor(n / 64) % 64, 128 + n % 64) end
    return string.char(240 + math.floor(n / 262144), 128 + math.floor(n / 4096) % 64, 128 + math.floor(n / 64) % 64, 128 + n % 64)
end
function M.isUtf8(s)
    local i = 1
    while i <= #s do
        local c, count, n = s:byte(i), 0, 0
        if c < 128 then count, n = 1, c
        elseif c >= 194 and c <= 223 then count, n = 2, c - 192
        elseif c >= 224 and c <= 239 then count, n = 3, c - 224
        elseif c >= 240 and c <= 244 then count, n = 4, c - 240
        else return false end
        for j = 1, count - 1 do
            local b = s:byte(i + j)
            if not b or b < 128 or b > 191 then return false end
            n = n * 64 + b - 128
        end
        if (count == 3 and n < 2048) or (count == 4 and n < 65536) or n > 1114111 or (n >= 55296 and n <= 57343) then return false end
        i = i + count
    end
    return true
end
function M.text(s)
    s = clean(s)
    if M.isUtf8(s) then return s end
    local ok, encoding = pcall(require, 'encoding')
    if ok then return encoding.UTF8(s, 'CP1251') end
    return s
end
local function utf16(s, big)
    if s:sub(1, 2) == '\255\254' then big, s = false, s:sub(3)
    elseif s:sub(1, 2) == '\254\255' then big, s = true, s:sub(3) end
    local out, high = {}, nil
    for i = 1, #s - 1, 2 do
        local a, b = s:byte(i, i + 1)
        local n = big and a * 256 + b or b * 256 + a
        if n == 0 then break end
        if n >= 55296 and n <= 56319 then high = n
        elseif n >= 56320 and n <= 57343 and high then
            out[#out + 1] = utf8char(65536 + (high - 55296) * 1024 + n - 56320); high = nil
        elseif n < 55296 or n > 57343 then out[#out + 1] = utf8char(n); high = nil end
    end
    return clean(table.concat(out))
end
local function id3Text(data)
    local kind = data:byte(1)
    if kind == 1 or kind == 2 then return utf16(data:sub(2), kind == 2) end
    return M.text(data:sub(2))
end
function M.id3v2(data)
    local tags = {}
    if not data or data:sub(1, 3) ~= 'ID3' or #data < 10 then return tags end
    local version, flags = data:byte(4), data:byte(6)
    if version < 2 or version > 4 then return tags end
    local body = data:sub(11, 10 + math.min(integer(data:sub(7, 10), true), 1048576))
    if flags >= 128 then body = body:gsub('\255%z', '\255') end
    local pos = 1
    if flags % 128 >= 64 then
        if version == 2 then return tags end
        pos = integer(body:sub(1, 4), version == 4) + (version == 3 and 5 or 1)
    end
    while pos + (version == 2 and 5 or 9) <= #body do
        local header = version == 2 and 6 or 10
        local name = body:sub(pos, pos + (version == 2 and 2 or 3))
        if not name:match('^[A-Z0-9]+$') then break end
        local size = integer(body:sub(pos + (version == 2 and 3 or 4), pos + (version == 2 and 5 or 7)), version == 4)
        if size <= 0 or pos + header + size - 1 > #body then break end
        local flag = version == 2 and 0 or body:byte(pos + 9)
        local compressed = version == 3 and flag >= 32 or version == 4 and (flag % 16 >= 4)
        if not compressed then
            local payload = body:sub(pos + header, pos + header + size - 1)
            if version == 4 and flag % 4 >= 2 then payload = payload:gsub('\255%z', '\255') end
            if name == 'TIT2' or name == 'TT2' then tags.title = id3Text(payload)
            elseif name == 'TPE1' or name == 'TP1' then tags.artist = id3Text(payload)
            elseif name == 'TALB' or name == 'TAL' then tags.album = id3Text(payload)
            elseif name == 'TPE2' or name == 'TP2' then tags.album_artist = id3Text(payload)
            elseif name == 'TRCK' or name == 'TRK' then tags.track = id3Text(payload)
            elseif name == 'TPOS' or name == 'TPA' then tags.disc = id3Text(payload) end
        end
        pos = pos + header + size
    end
    return tags
end
function M.parseTags(raw)
    local tags = M.id3v2(raw.id3v2)
    if raw.id3 and raw.id3:sub(1, 3) == 'TAG' then
        if not tags.title or tags.title == '' then tags.title = M.text(raw.id3:sub(4, 33)) end
        if not tags.artist or tags.artist == '' then tags.artist = M.text(raw.id3:sub(34, 63)) end
        if not tags.album or tags.album == '' then tags.album = M.text(raw.id3:sub(64, 93)) end
    end
    -- Ogg comments and MP4/iTunes metadata (BASS_TAG_MP4) share the key=value list format.
    for line in ((raw.ogg or '') .. '\0' .. (raw.mp4 or '')):gmatch('[^%z]+') do
        local key, value = line:match('^([^=]+)=(.*)$')
        if key then
            key, value = key:upper(), M.text(value)
            if value ~= '' then
                local field = ({TITLE = 'title', ARTIST = 'artist', ALBUM = 'album', ALBUMARTIST = 'album_artist',
                    TRACKNUMBER = 'track', DISCNUMBER = 'disc', TRACK = 'track', DISC = 'disc'})[key]
                if field then tags[field] = value end
            end
        end
    end
    local title = (raw.meta or ''):match("[Ss]tream[Tt]itle%s*=%s*'(.-)';")
        or (raw.meta or ''):match('[Ss]tream[Tt]itle%s*=%s*"(.-)";')
    if title and title ~= '' then
        title = M.text(title:gsub("\\'", "'"))
        local artist, song = title:match('^(.-) %- (.+)$')
        tags.title, tags.artist = song or title, artist or ''
    end
    for line in ((raw.icy or '') .. '\0' .. (raw.http or '')):gmatch('[^%z\r\n]+') do
        local name, value = line:match('^([^:]+):%s*(.*)$')
        if name and name:lower() == 'icy-name' then tags.station = M.text(value) end
    end
    for key, value in pairs(tags) do if value == '' then tags[key] = nil end end
    return tags
end

-- The Linda queue transfers ownership atomically: receive removes the result.
-- Both cancellation and the producer drain it, so a late result has one disposer.
local function connectWorker(linda, dll, bridgePath, definitions, source, device)
    local ffi = require 'ffi'
    ffi.cdef(definitions)
    local bass, bridge = ffi.load(dll), ffi.load(bridgePath)
    local owned, job = 0, nil
    set_finalizer(function()
        if job ~= nil then bridge.RadioConnectRelease(job) end
        if owned ~= 0 then bass.BASS_StreamFree(owned) end
        -- On Lua shutdown a result might have been queued without being adopted.
        local _, result = linda:receive(0, 'result')
        if result and result.id ~= 0 then bass.BASS_StreamFree(result.id) end
    end)
    if linda:get('cancel') then return end
    job = bridge.RadioConnectStart(dll, source, device)
    local code = -1
    if job ~= nil then
        local stream, error = ffi.new('unsigned int[1]'), ffi.new('int[1]')
        while not linda:get('cancel') do
            if bridge.RadioConnectPoll(job, stream, error) ~= 0 then
                owned, code = tonumber(stream[0]), tonumber(error[0]); break
            end
            linda:receive(0.01, 'wake')
        end
        bridge.RadioConnectRelease(job); job = nil
    end
    if linda:get('cancel') then return end
    linda:send('result', {id = owned, code = code})
    owned = 0
    -- Keep the lane alive until receipt or cancellation. Its finalizer owns any
    -- unclaimed result, including when MoonLoader closes the parent Lua state.
    while not linda:get('received') and not linda:get('cancel') do linda:receive(0.01, 'wake') end
end

-- GTA's main loop only sleeps while its window is in the background (WinMain,
-- the check at 0x748A89), so Radio's own end-of-track poll stops with it. This
-- lane keeps local music going: it acts only once the game thread's heartbeat is
-- stale AND the current stream has ended, then plays the next precomputed path.
-- 'busy' plus a heartbeat re-check makes the hand-back race free: either the lane
-- sees a fresh beat and backs off, or the game thread sees busy and waits.
-- The lane owns only streams it created; the one it hands back is marked adopted.
local STALE_MS = 1500
local function advanceWorker(linda, dll, definitions, first, paths)
    local ffi = require 'ffi'
    ffi.cdef(definitions)
    pcall(ffi.cdef, 'unsigned long __stdcall GetTickCount(void);')
    local bass, kernel = ffi.load(dll), ffi.C
    local current, created, step = first, 0, 0
    set_finalizer(function()
        if created ~= 0 and created ~= linda:get('adopted') then bass.BASS_StreamFree(created) end
    end)
    local function stale()
        return (tonumber(kernel.GetTickCount()) - (linda:get('beat') or 0)) % 4294967296 > STALE_MS
    end
    while not linda:get('halt') do
        if step < #paths and stale() and bass.BASS_ChannelIsActive(current) == 0 then
            linda:set('busy', true)
            if stale() and not linda:get('halt') then
                local nextId = 0
                while nextId == 0 and step < #paths do
                    step = step + 1
                    nextId = bass.BASS_StreamCreateFile(0, paths[step], 0, 0, 0)
                end
                if nextId ~= 0 then
                    bass.BASS_ChannelSetDevice(nextId, bass.BASS_ChannelGetDevice(current))
                    local shared = math.max(0.01, math.min(1, (tonumber(bass.BASS_GetConfig(5)) or 10000) / 10000))
                    bass.BASS_ChannelSetAttribute(nextId, 2, (linda:get('gain') or 1) / shared)
                    bass.BASS_ChannelPlay(nextId, 0)
                    if created ~= 0 then bass.BASS_StreamFree(created) end
                    current, created = nextId, nextId
                    linda:set('state', {id = tonumber(nextId), step = step})
                end
            end
            linda:set('busy', nil)
        end
        linda:receive(0.2, 'wake')
    end
end

local function advancerFactory(dll)
    local lanes = require 'lanes'
    if lanes.configure then lanes = lanes.configure{with_timers = false} end
    pcall(ffi.cdef, 'unsigned long __stdcall GetTickCount(void);')
    assert(ffi.C.GetTickCount)
    local generate = lanes.gen('*', {cancelstep = false, package = {path = package.path, cpath = package.cpath}}, advanceWorker)
    return function(first, paths)
        local linda = lanes.linda()
        return {linda = linda, lane = generate(linda, dll, CDEF, first, paths), tick = function() return tonumber(ffi.C.GetTickCount()) end}
    end
end

local function workerFactory(dll, bass, bridgePath)
    local lanes = require 'lanes'
    if lanes.configure then lanes = lanes.configure{with_timers = false} end
    local bridge = ffi.load(bridgePath)
    assert(bridge.RadioConnectStart and bridge.RadioConnectPoll and bridge.RadioConnectRelease)
    local generate = lanes.gen('*', {cancelstep = false, package = {path = package.path, cpath = package.cpath}}, connectWorker)
    return function(source)
        local linda = lanes.linda()
        local lane = generate(linda, dll, bridgePath, CDEF, source, tonumber(bass.BASS_GetDevice()))
        local job = {lane = lane, bridge = bridge}
        function job:poll()
            local _, result = linda:receive(0, 'result')
            if result then
                linda:set('received', true); linda:send('wake', true)
                return true, result.id, result.code
            end
            if lane.status == 'error' or lane.status == 'cancelled' then return true, 0, -1 end
            return false
        end
        function job:cancel()
            linda:set('cancel', true); linda:send('wake', true)
            local _, result = linda:receive(0, 'result')
            if result and result.id ~= 0 then bass.BASS_StreamFree(result.id) end
        end
        return job
    end
end

function M.new(opts)
    opts = opts or {}
    local native = opts.load or loadAudioStream
    local log = opts.log or print
    local pluginPath = (opts.pluginPath or (getWorkingDirectory() .. '/lib/radio/codecs/bassflac.dll')):gsub('/', '\\')
    local bass, attempted, registered, failure, factory
    local audio = {pending = {}, retired = {}, alive = true}
    local fallback = opts.fallback or {
        release = releaseAudioStream, volume = setAudioStreamVolume, status = getAudioStreamState,
        action = setAudioStreamState, length = getAudioStreamLength,
    }
    function audio:initialize()
        if attempted then return registered, failure end
        attempted = true
        local dll = opts.dll or (jit.os == 'Windows' and getGameDirectory() .. '\\bass.dll' or '')
        local ok, result = pcall(opts.openBass or function() return ffi.load(dll) end)
        if ok and result then bass = result else failure = tostring(result); log(failure); return false, failure end
        local handle = bass.BASS_PluginLoad(pluginPath, 0)
        local code = handle == 0 and bass.BASS_ErrorGetCode() or 0
        registered = handle ~= 0 or code == 14
        if not registered then failure = ('Could not load %s (%s).'):format(pluginPath, errorText(code)); log(failure)
        else log('FLAC decoder ready (BASSFLAC).') end
        -- Code 14 is BASS_ERROR_ALREADY: registered by an earlier load or another Radio state.
        self.decoders = registered and {'FLAC'} or {}
        local folder = pluginPath:match('^(.*\\)') or ''
        for _, addon in ipairs(opts.addons or M.ADDONS) do
            local path = folder .. addon.file .. '.dll'
            local plugin = bass.BASS_PluginLoad(path, 0)
            local addonCode = plugin == 0 and bass.BASS_ErrorGetCode() or 0
            if plugin ~= 0 or addonCode == 14 then self.decoders[#self.decoders + 1] = addon.label
            else log(('Optional %s decoder unavailable: %s (%s).'):format(addon.label, path, errorText(addonCode))) end
        end
        log('Decoders: ' .. table.concat(self.decoders, ', '))
        if opts.workerFactory ~= nil then factory = opts.workerFactory or nil
        else
            local workerOK, value = pcall(workerFactory, dll, bass, (getWorkingDirectory() .. '/lib/radio/native/radio_connect.dll'):gsub('/', '\\'))
            if workerOK then factory = value else log('Threaded connects unavailable; synchronous fallback: ' .. tostring(value)) end
        end
        if opts.advancer ~= nil then self.advancer = opts.advancer or nil
        else
            local advanceOK, value = pcall(advancerFactory, dll)
            if advanceOK then self.advancer = value else log('Background track advance unavailable: ' .. tostring(value)) end
        end
        return registered, failure
    end
    local function wrap(id, backend, source) return {id = id, backend = backend, source = source, remote = remote(source)} end
    local function moon(source, directError)
        local path = remote(source) and source or source:gsub('/', '\\')
        local ok, handle = pcall(native, path)
        if ok and handle and handle ~= 0 then return wrap(handle, 'MoonLoader fallback', source) end
        return nil, directError or (ok and 'audio stream could not be opened' or tostring(handle))
    end
    --[[
        Outputs. An ENABLED device is usable: SA-MP initializes only the one it
        plays on (BASS "Default", which follows the system's default output),
        so every other real device read as unavailable - initialized or not
        was the test before 2.2.1, and under Proton/PipeWire that left the
        whole list unavailable but Default. A chosen output nobody initialized
        is initialized here, on demand (ensureOutput).
    ]]
    function audio:outputs()
        self:initialize()
        local devices = {}
        if not bass then return devices end
        local info = ffi.new('RADIO_DEVICEINFO[1]')
        local band = require('bit').band
        for id = 1, 256 do
            if bass.BASS_GetDeviceInfo(id, info) == 0 then break end
            local flags = tonumber(info[0].flags)
            local name = info[0].name ~= nil and ffi.string(info[0].name) or ('Device ' .. id)
            local driver = info[0].driver ~= nil and ffi.string(info[0].driver) or ''
            devices[#devices + 1] = {id = id, name = M.text(name), key = driver ~= '' and driver or name,
                available = band(flags, 1) ~= 0, initialized = band(flags, 4) ~= 0,
                default = band(flags, 2) ~= 0, follows = driver == '' and name == 'Default'}
        end
        return devices
    end
    -- Initialize an enabled output nobody has. BASS_Init also makes it the
    -- calling thread's current device - this is the game thread, where SA-MP
    -- creates its own audio streams - so the previous device is put back.
    local function ensureOutput(device)
        if device.initialized then return true end
        if not bass.BASS_Init then return false, 'BASS_Init unavailable' end
        local previous = bass.BASS_GetDevice()
        local ok = bass.BASS_Init(device.id, 44100, 0, nil, nil) ~= 0
        local code = ok and 0 or bass.BASS_ErrorGetCode()
        if previous ~= 0xFFFFFFFF then bass.BASS_SetDevice(previous) end
        if ok or code == 14 then   -- BASS_ERROR_ALREADY: someone just did
            device.initialized = true
            log(('Initialized audio output %d (%s) for Radio.'):format(device.id, device.name))
            return true
        end
        return false, errorText(code)
    end
    function audio:selectOutput(key, handle)
        local target, first
        for _, device in ipairs(self:outputs()) do
            if device.available then
                first = first or device
                if key == '' and device.default or key ~= '' and device.key == key then target = device; break end
            end
        end
        if key == '' then target = target or first end
        if not target then return false, 'Output is disabled or disconnected. Choose another output and Refresh.' end
        local ready, why = ensureOutput(target)
        if not ready then return false, 'Could not open that output: ' .. tostring(why) end
        if handle then
            if handle.backend ~= 'BASS' then return false, 'Output switching requires the direct BASS backend.' end
            if bass.BASS_ChannelSetDevice(handle.id, target.id) == 0 then return false, errorText(bass.BASS_ErrorGetCode()) end
        end
        self.output = key
        return true
    end
    local function playbackHandle(id, source)
        local device = tonumber(bass.BASS_ChannelGetDevice(id))
        local info = ffi.new('RADIO_DEVICEINFO[1]')
        local usable = device and device > 0 and bass.BASS_GetDeviceInfo(device, info) ~= 0
            and require('bit').band(info[0].flags, 5) == 5
        if not usable then
            local target
            for index = 1, 256 do
                if bass.BASS_GetDeviceInfo(index, info) == 0 then break end
                if require('bit').band(info[0].flags, 5) == 5 then
                    target = target or index
                    if require('bit').band(info[0].flags, 2) ~= 0 then target = index; break end
                end
            end
            if not target or bass.BASS_ChannelSetDevice(id, target) == 0 then
                bass.BASS_StreamFree(id)
                log('No initialized audible BASS output; trying MoonLoader playback.')
                return moon(source, 'No initialized audible BASS output device')
            end
            log(('Moved Radio channel from device %s to audible device %d.'):format(tostring(device), target))
        end
        local handle = wrap(tonumber(id), 'BASS', source)
        if audio.output and audio.output ~= '' then
            local ok, err = audio:selectOutput(audio.output, handle)
            if not ok then log('Saved output unavailable; keeping current audio output. ' .. err) end
        end
        return handle
    end
    function audio:load(source)
        self:initialize()
        local code
        if bass then
            local ok, handle = pcall(function()
                if remote(source) then return bass.BASS_StreamCreateURL(source, 0, 0, nil, nil) end
                return bass.BASS_StreamCreateFile(0, source:gsub('/', '\\'), 0, 0, 0)
            end)
            if ok and handle and handle ~= 0 then return playbackHandle(handle, source) end
            code = bass.BASS_ErrorGetCode()
        end
        return moon(source, code and errorText(code))
    end
    function audio:open(source, callback, valid)
        self:initialize()
        if not self.alive or not valid() then return end
        if remote(source) and bass and factory then
            local ok, worker = pcall(factory, source)
            if ok then self.pending[#self.pending + 1] = {worker = worker, source = source, callback = callback, valid = valid}; return end
            log('Connect worker failed; synchronous fallback: ' .. tostring(worker))
        end
        callback(self:load(source))
    end
    function audio:pump()
        for i = #self.retired, 1, -1 do
            local worker = self.retired[i]
            if not worker.lane or worker.lane.status == 'done' or worker.lane.status == 'error' or worker.lane.status == 'cancelled' then
                table.remove(self.retired, i)
            end
        end
        for i = #self.pending, 1, -1 do
            local request = self.pending[i]
            if not request.valid() then
                request.worker:cancel(); self.retired[#self.retired + 1] = request.worker; table.remove(self.pending, i)
            else
                local done, id, code = request.worker:poll()
                if done then
                    table.remove(self.pending, i)
                    self.retired[#self.retired + 1] = request.worker
                    local handle, err
                    if id and id ~= 0 then handle, err = playbackHandle(id, request.source)
                    else handle, err = moon(request.source, errorText(code)) end
                    if not self.alive or not request.valid() then if handle then self:release(handle) end
                    else request.callback(handle, err) end
                end
            end
        end
    end
    -- Hand the upcoming local tracks to the background advancer for this handle.
    function audio:watch(h, paths, level)
        self:unwatch()
        if not self.alive or not self.advancer or not h or h.backend ~= 'BASS' or #paths == 0 then return false end
        local native = {}
        for i, path in ipairs(paths) do native[i] = path:gsub('/', '\\') end
        local ok, job = pcall(self.advancer, h.id, native)
        if not ok then log('Background track advance failed to start: ' .. tostring(job)); return false end
        self.watching = {job = job, handle = h, paths = paths}
        self:beat(level)
        return true
    end
    function audio:unwatch(adopted)
        local w = self.watching
        if not w then return end
        self.watching = nil
        if adopted then w.job.linda:set('adopted', adopted) end
        w.job.linda:set('halt', true); w.job.linda:send('wake', true)
        self.retired[#self.retired + 1] = w.job
    end
    -- Every game tick: keep the lane idle, and take back what it played while the
    -- game was frozen. Returns the adopted handle and its 1-based step, if any.
    function audio:beat(level)
        local w = self.watching
        if not w then return nil end
        local linda = w.job.linda
        linda:set('beat', w.job.tick())
        if level then linda:set('gain', level * M.GAIN) end
        -- An advance already under way only opens one file; wait it out.
        for _ = 1, 50 do
            if not linda:get('busy') then break end
            linda:receive(0.005, 'never')
        end
        local state = linda:get('state')
        if not state then return nil end
        local handle = wrap(state.id, 'BASS', w.paths[state.step])
        self:unwatch(state.id)
        return handle, state.step
    end
    function audio:cancel()
        for _, request in ipairs(self.pending) do request.worker:cancel(); self.retired[#self.retired + 1] = request.worker end
        self.pending = {}
    end
    function audio:shutdown()
        self.alive = false; self:cancel(); self:unwatch()
        if self.probe then bass.BASS_StreamFree(self.probe); self.probe = nil end
    end
    function audio:release(h)
        if self.watching and self.watching.handle == h then self:unwatch() end
        if h.freed then return end
        h.freed = true
        if h.backend == 'BASS' then bass.BASS_ChannelStop(h.id); bass.BASS_StreamFree(h.id)
        else fallback.release(h.id) end
    end
    function audio:volume(h, value)
        if h.backend == 'BASS' then
            h.level, h.shared = value, sharedScale(bass)
            return bass.BASS_ChannelSetAttribute(h.id, 2, value * M.GAIN / h.shared) ~= 0
        end
        -- Only the direct BASS channel can amplify; MoonLoader playback stays at most at normal level.
        fallback.volume(h.id, math.min(1, value)); return true
    end
    function audio:action(h, action)
        if h.backend ~= 'BASS' then fallback.action(h.id, ({STOP = 0, PLAY = 1, PAUSE = 2, RESUME = 3})[action]); return true end
        local ok
        if action == 'PAUSE' then ok = bass.BASS_ChannelPause(h.id)
        elseif action == 'STOP' then ok = bass.BASS_ChannelStop(h.id)
        else
            ok = bass.BASS_ChannelPlay(h.id, 0)
            if ok ~= 0 then
                local value = ffi.new('float[1]')
                bass.BASS_ChannelGetAttribute(h.id, 2, value)
                local device = tonumber(bass.BASS_ChannelGetDevice(h.id))
                local info = ffi.new('RADIO_DEVICEINFO[1]')
                local name = bass.BASS_GetDeviceInfo(device, info) ~= 0 and info[0].name ~= nil
                    and ffi.string(info[0].name) or 'unknown'
                log(('Playback output: device=%d (%s), channel volume=%.2f, shared stream volume=%d.'):format(
                    device, name, tonumber(value[0]), tonumber(bass.BASS_GetConfig(5))))
            end
        end
        return ok ~= 0, ok == 0 and errorText(bass.BASS_ErrorGetCode()) or nil
    end
    function audio:status(h)
        -- Polled while playing: follow the game's radio slider if it moved.
        if h.backend == 'BASS' and h.level and sharedScale(bass) ~= h.shared then self:volume(h, h.level) end
        local state = h.backend == 'BASS' and bass.BASS_ChannelIsActive(h.id) or fallback.status(h.id)
        return (h.backend == 'BASS' and state == 0 or h.backend ~= 'BASS' and state == -1) and 'STOPPED' or 'ACTIVE'
    end
    local function seconds(h, getter)
        if h.backend ~= 'BASS' then return 0 end
        local bytes = getter(h.id, 0)
        local value = tonumber(bytes)
        if value < 0 or value >= 18446744073709549568 then return 0 end
        local time = bass.BASS_ChannelBytes2Seconds(h.id, bytes)
        return time == time and time > 0 and time < math.huge and time or 0
    end
    function audio:position(h) return h.backend == 'BASS' and seconds(h, bass.BASS_ChannelGetPosition) or 0 end
    function audio:length(h)
        if h.backend == 'BASS' then return seconds(h, bass.BASS_ChannelGetLength) end
        return 0 -- MoonLoader cannot expose a seek cursor, even if it knows length.
    end
    function audio:seek(h, time)
        if h.backend ~= 'BASS' or time < 0 or time ~= time then return false end
        local length = self:length(h)
        if length <= 0 then return false end
        return bass.BASS_ChannelSetPosition(h.id, bass.BASS_ChannelSeconds2Bytes(h.id, math.min(length, time)), 0) ~= 0
    end
    local function tag(h, kind, shape)
        local value = bass.BASS_ChannelGetTags(h.id, kind)
        if value == nil or value == ffi.NULL then return nil end
        if type(value) == 'string' then return value end
        if shape == 'id3' then return ffi.string(value, 128) end
        if shape == 'id3v2' then
            local header = ffi.string(value, 10)
            if header:sub(1, 3) ~= 'ID3' then return nil end
            return ffi.string(value, 10 + math.min(1048576, integer(header:sub(7, 10), true)))
        end
        if shape == 'multi' then
            local size = 0
            while size < 65535 do
                if value[size] == 0 and value[size + 1] == 0 then return ffi.string(value, size + 1) end
                size = size + 1
            end
            return nil
        end
        return ffi.string(value)
    end
    function audio:tags(h)
        if h.backend ~= 'BASS' then return {} end
        if not h.remote and h.cachedTags then return h.cachedTags end
        local tags = M.parseTags{
            meta = tag(h, 5), ogg = tag(h, 2, 'multi'), icy = tag(h, 4, 'multi'), http = tag(h, 3, 'multi'),
            id3v2 = not h.remote and tag(h, 1, 'id3v2'), id3 = not h.remote and tag(h, 0, 'id3'),
            mp4 = not h.remote and tag(h, 7, 'multi'),
        }
        if not h.remote then h.cachedTags = tags end
        return tags
    end
    function audio:inspect(source)
        if remote(source) then return nil, 'Only local files are indexed.' end
        self:initialize()
        if not bass then return nil, 'BASS unavailable' end
        local id = bass.BASS_StreamCreateFile(0, source:gsub('/', '\\'), 0, 0, 0x200000)
        if id == 0 then return nil, errorText(bass.BASS_ErrorGetCode()) end
        self.probe = id
        local ok, result = pcall(function()
            local handle = wrap(id, 'BASS', source)
            local tags = self:tags(handle)
            tags.duration = self:length(handle)
            return tags
        end)
        bass.BASS_StreamFree(id); self.probe = nil
        if ok then return result end
        return nil, tostring(result)
    end
    function audio:backend(h) return h and h.backend or (bass and 'BASS' or 'MoonLoader fallback') end
    return audio
end
M._VERSION = '2.2.1'  -- versioned from radio 2.2.1, for the release manifest
return M
