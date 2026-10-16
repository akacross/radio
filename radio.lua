-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("radio")
script_description("Music and internet-radio player: your local library and stations on their own channel, with an on-screen HUD and hotkeys.")
script_version("2.2.3")
script_authors("akacross")
script_url("https://gitlab.com/akacross/radio")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = 'radio'
local MOD_ID        = 'radio'
local REPO_URL      = 'https://gitlab.com/akacross/radio'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate: set first thing in onScriptTerminate; the UI's frame and every
-- worker check it before they draw or send (docs/CRASH_ANALYSIS.md).
local terminating = false

local VERSION_TEXT = scriptVersion

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
local DEPENDENCIES = {
    {name = 'moonloader',       var = 'ml'},
    {name = 'lfs',              var = 'lfs'},
    {name = 'memory',           var = 'mem'},
    {name = 'windows.message',  var = 'wm'},
    {name = 'samp.events',      var = 'sampev'},
    {name = 'radio.ui',         var = 'uiM'},
    {name = 'akacross.log',           var = 'logM'},
    {name = 'akacross.commands',      var = 'cmdM'},   -- chat commands, handed back on terminate
    {name = 'akacross.chat',    var = 'chatM'},
    {name = 'radio.core',       var = 'core'},
    {name = 'radio.artwork',    var = 'artwork'},
    {name = 'radio.catalog',    var = 'catalogM'},
    {name = 'radio.audio',      var = 'audioM'},
    {name = 'akacross.config',  var = 'configM'},
    {name = 'akacross.updater', var = 'updaterM'},
    {name = 'akacross.update_ui', var = 'updateUiM'},
    {name = 'akacross.claims',  var = 'claimsM'},   -- game.radio, against autobind's NoRadio   -- lib/radio/ui.lua draws the update UI with it
    {name = 'akacross.app',     var = 'appM'},   -- lib/radio/ui.lua builds its UI on it
    {name = 'akacross.hotkeys', var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
    {name = 'akacross.bass',    var = 'bassM', required = false},   -- SA-MP's bass.dll: status and the opt-in upgrade
}

-- Self-heal list: every file of the release closure that is ours to serve,
-- fetched by deps when absent (lib/akacross/test/entry_check.lua checks it is
-- complete). Third-party libraries are not ours to redistribute and stay out.
-- Not DEPENDENCIES, whose order is the require sequence.
local OWN_FILES = {
    'akacross/carbJsonConfig.lua', 'akacross/chat.lua', 'akacross/config.lua',
    'akacross/cursor.lua', 'akacross/deps.lua', 'akacross/font_atlas.lua', 'akacross/hash.lua',
    'akacross/hotkeys.lua', 'akacross/imgui_funcs.lua', 'akacross/interface.lua',
    'akacross/keybinds.lua', 'akacross/log.lua', 'akacross/notifications.lua',
    'akacross/overlay_client.lua', 'akacross/scale.lua', 'akacross/style.lua',
    'akacross/textures.lua', 'akacross/updater.lua', 'akacross/window.lua', 'akacross/omp_browser.lua', 'radio/artwork.lua',
    'radio/audio.lua', 'radio/catalog.lua', 'radio/core.lua', 'radio/ui.lua',
    'akacross/app.lua',
    'akacross/update_ui.lua',
    'akacross/claims.lua',
    'akacross/commands.lua',
    'akacross/perf.lua', 'akacross/perf_host.lua',   -- /perf, every mod at once
    'akacross/bass.lua',   -- SA-MP's bass.dll: status and the opt-in upgrade
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF), DEPENDENCIES and OWN_FILES above it differ.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------

-- Pinned to THIS release's tag, never a branch. A repair restores the bytes the
-- installed version shipped; fetching a missing file from main would install
-- newer code nobody asked for, which is an update - and updates are offered,
-- never pushed.
local LIB_URL = REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/'

-- Stage zero: fetch deps.lua itself when it is the file that is missing or too
-- old to run deps.prepare. Natives only - it repairs the thing it would import.
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then
        return false
    end
    local path = getWorkingDirectory() .. '\\lib\\akacross\\deps.lua'
    local probe = io.open(path, 'rb')
    local text = probe and probe:read('*a') or ''
    if probe then probe:close() end
    if text:find('function deps.prepare', 1, true) then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local markerDir = getWorkingDirectory() .. '\\config\\' .. MOD_ID
        local mf = io.open(markerDir .. '\\.depsboot', 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(markerDir)
        mf = io.open(markerDir .. '\\.depsboot', 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end

    print('[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing') .. ' - fetching it, then repairing the rest')
    createDirectory(getWorkingDirectory() .. '\\lib')
    createDirectory(getWorkingDirectory() .. '\\lib\\akacross')
    local staging = path .. '.new'
    os.remove(staging)
    downloadUrlToFile(LIB_URL .. 'akacross/deps.lua', staging, function(_, status)
        if status == 6 then
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not loadfile(staging) then os.remove(staging) return end
                os.remove(path)
                if not os.rename(staging, path) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(path, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end
    end)
    return true
end

if bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- Everything after stage zero is deps.prepare: sync against this release's
-- manifest (fetched once when absent), self-heal missing files, then load
-- DEPENDENCIES in order. `repairing` means a download is under way and the
-- script reloads when it lands, so this instance parks.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.prepare) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.prepare{
    label        = shortName:upper(),
    mod          = MOD_ID,
    version      = scriptVersion,
    manifestUrls = {   -- this version's manifest only; deps rejects any other version
        LIB_URL .. MOD_ID .. '/manifest.lua',
    },
    files        = OWN_FILES,
    baseUrl      = LIB_URL,
    markerDir    = getWorkingDirectory() .. '\\config\\' .. MOD_ID,
    reinstallUrl = REPO_URL .. '/-/releases',
    reload       = function() thisScriptRef:reload() end,
    dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
-- deps.load has already printed what is missing and installed a main() that
-- repeats it in chat; a module cannot abort the chunk that required it.
if not depReport.ok then return end

local ml       = modules.ml
local lfs      = modules.lfs
local mem      = modules.mem
local wm       = modules.wm
local sampev   = modules.sampev
local uiM      = modules.uiM
local chatM    = modules.chatM
local core     = modules.core
local artwork  = modules.artwork
local catalogM = modules.catalogM
local audioM   = modules.audioM
local configM  = modules.configM
local updaterM = modules.updaterM

-- errors and warnings to moonloader.log, info and above to logs\akacross.log
local logM = modules.logM
local cmdM = modules.cmdM
local log = logM.setup{name = scriptName, formerly = 'Radio'}   -- script_name was 'Radio' before 2.2.1
local hotkeysM = modules.hotkeysM
local claimsM = modules.claimsM
local bassM = modules.bassM   -- optional: nil leaves the BASS upgrade out
-- The claim set (akacross.claims): game.radio while NoRadio is on, ahead of
-- autobind's own NoRadio, which patches the same instruction (0x4EB9A0).
local claimSet = claimsM.join{script = scriptName, supersedes = {'autobind'}, log = log}

local say = chatM.helpers('Radio', 'radio')
local catalog = catalogM.new()
local artworkResolver = artwork.resolver()
local audio = audioM.new{log = log.info}
-- Radio 2.2's own files; read once to migrate, never written or removed.
local legacySettingsPath = getWorkingDirectory() .. '\\config\\radio.ini'
local legacyResumePath = getWorkingDirectory() .. '\\config\\radio-resume.json'
local cachePath = getWorkingDirectory() .. '\\resource\\audio\\radio\\pls\\'
local defaults = {
    toggle = true, noradio = false,
    imgui = {pos = {3, 223}, size = {84, 25}, color = {0}},
    folders = {{name = 'default location', folder = getWorkingDirectory() .. '\\resource\\audio\\radio'}},
    musicid = 1, music = {}, stationid = 1,
    stations = {
        {station = 'https://hzgaming.net/horizonfm/radio.pls', name = 'HZG radio'},
        {station = 'https://akacross.com/akacross.pls', name = 'akacross radio'},
        {station = 'http://pulseedm.cdnstream1.com:8124/1373_128', name = 'PulseDEM'},
        {station = 'http://stream.dancewave.online:8080/dance.mp3.m3u', name = 'Dance Wave'},
    },
    player = {music_player = 1, last_kind = 'radio', pause_play = false, stop = true, volume = 1,
        output_device = '', advance = true, background_play = false, muted = false, announce = true, repeat_mode = 'all', shuffle = false,
        bass_notice = ''},   -- the outdated BASS version the one-time notice was given for
}
local radio = core.copy(defaults)
local ready, scanning = false, false
local library, downloads, messages = {}, {}, {}
local chatCommands = {'radio', 'stations', 'music'}
local resumePositions, resumeLastMusic, resumeDirty = nil, nil, false
-- Bound checkpoints so a saved file always loads whole and stays far below the 4 MB limit.
local MAX_RESUME_POSITIONS, resumeCount, resumeSaveFailed = 10000, 0, false
local sequence, scanGeneration = 0, 0
local artworkState, artworkRequestKey, artworkDownload, temporaryArtwork = {status = 'missing'}, nil, nil, {}
local function retireArtworkFile(path)
    if not path then return end
    temporaryArtwork[path] = 'retired'
    -- Windows refuses to delete a file a reader still holds, so retry those. A file
    -- already gone is done; otherwise a path retired twice would retry forever.
    if os.remove(path) or not doesFileExist(path) then temporaryArtwork[path] = nil end
end
local player, ui, patchOriginal
local libraryView, queueSummaryCache = core.libraryView(), nil
-- core.track is a dozen string operations and a fresh table; the menu asks for
-- every visible row's track twice a frame, the now-playing header once more.
-- Kept per item until the library (or the tags it reads) changes.
local trackCache, libraryRevision = setmetatable({}, {__mode = 'k'}), 0
local function trackOf(item)
    local track = trackCache[item]
    if not track then
        track = core.track(item, catalog.records)
        track.key = core.pathKey(item.file)
        trackCache[item] = track
    end
    return track
end
local function refreshLibrary()
    libraryView:update(library, radio.music, catalog.records)
    queueSummaryCache = nil
    trackCache, libraryRevision = setmetatable({}, {__mode = 'k'}), libraryRevision + 1
end
refreshLibrary()

local function report(message)
    log.info(tostring(message))
    messages[#messages + 1] = tostring(message)
end

local function readFile(path, limit)
    local file, err = io.open(path, 'rb')
    if not file then
        return nil, err
    end
    local body = file:read(limit and limit + 1 or '*a')
    file:close()
    if not body then
        return nil, 'Empty file: ' .. path
    end
    if limit and #body > limit then
        return nil, 'File is too large: ' .. path
    end
    return body
end

-- Settings, interface preferences and resume points are one akacross.config set
-- under config/radio/, shared with the other akacross mods: staged saves that
-- keep a .bak, recovery from it, and dirty saving a moment after any change.
-- The hotkeys, in config/radio/keybinds.json since 2.2.1 (settings.json held
-- them before; migrated below). Unbound until the player binds them.
local BIND_ROWS = {
    {key = 'play_pause', label = 'Play / pause', trigger = 'KeyPressed'},
    {key = 'next', label = 'Next', trigger = 'KeyPressed'},
    {key = 'previous', label = 'Previous', trigger = 'KeyPressed'},
    {key = 'volume_up', label = 'Volume up', trigger = 'KeyPressed'},
    {key = 'volume_down', label = 'Volume down', trigger = 'KeyPressed'},
    {key = 'mute', label = 'Mute', trigger = 'KeyPressed'},
}
Keybinds = {}
for _, row in ipairs(BIND_ROWS) do
    Keybinds[row.key] = {Toggle = require('ffi').new('bool[1]', true), Keys = {}, Types = {}}
end
-- The bind set (akacross.hotkeys): made before the config loads, so it holds
-- the shipped chords; `menu` adds the bindable Menu key (unbound).
local bindSet = hotkeysM.set{binds = Keybinds, rows = BIND_ROWS, log = log,
    menu = function() if ui then ui:toggle() end end}

local cfg = configM.open('radio')
-- Saved lists replace the defaults rather than merging into them: clear only
-- what the file is about to restore.
cfg:register('settings', radio, {schema = {version = 2,
    -- 1 -> 2: the hotkeys moved to keybinds.json. A key the table no longer
    -- has never loads, so they are read from the raw text.
    migrations = {[1] = function(t, raw)
        t.hotkeys = nil
        local saved = raw and raw:match('"hotkeys"%s*:%s*(%b{})')
        if not saved then return end
        for name, bind in pairs(Keybinds) do
            local old = hotkeysM.chordFromRaw(saved, name)
            if old then
                bind.Keys, bind.Types = old.Keys, old.Types
                if old.enabled ~= nil then bind.Toggle[0] = old.enabled end
            end
        end
    end}}, clear = function(t, raw)
    for _, key in ipairs({'stations', 'music', 'folders'}) do
        if raw:find('"' .. key .. '"', 1, true) then t[key] = {} end
    end
end})
cfg:register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
-- Resume points change every few seconds of music and can hold thousands of
-- paths, so they save on their own schedule rather than through polling.
local resume = {lastMusic = '', positions = {}}
cfg:register('resume', resume, {schema = {version = 1}, autosave = false, clear = function(t, raw)
    if raw:find('"positions"', 1, true) then t.positions = {} end
end})
cfg:autosave{quiet = 2000}

-- The config set holds this table, so validation rewrites it in place.
local function normalizeSettings(value)
    value = core.normalize(value or radio, defaults)
    for key in pairs(radio) do radio[key] = nil end
    for key, item in pairs(value) do radio[key] = item end
end

local function fileExists(path)
    local file = io.open(path, 'rb') or io.open((path:gsub('\\', '/')), 'rb')
    if file then file:close(); return true end
    return false
end

-- Plain JSON from Radio 2.2's own files, or their .bak.
local function readLegacy(path)
    for _, candidate in ipairs({path, path .. '.bak'}) do
        local body = readFile(candidate, 4 * 1024 * 1024)
        local ok, value = false, nil
        if body then ok, value = pcall(decodeJson, body) end
        if ok and type(value) == 'table' then return value end
    end
end

-- Loads (or reloads) settings; on first run under config/radio/ it migrates radio.ini.
local function loadSettings()
    local path = cfg:path('settings')
    local fresh = not fileExists(path) and not fileExists(path .. '.bak')
    cfg:load('settings')
    -- after settings, whose 1 -> 2 migration carries the old hotkeys over
    cfg:load('keybinds')
    cfg:load('update')
    bindSet:repair(cfg, 'keybinds')
    if not cfg:loaded('settings') then
        report('Could not read config/radio/settings.json or its backup; it was left untouched and '
            .. 'changes are not saved over it. Fix or delete it, then Reload.')
        normalizeSettings()
        return false
    end
    local legacy = fresh and readLegacy(legacySettingsPath)
    if legacy then
        normalizeSettings(legacy)
        cfg:save('settings')
        report('Moved settings from config/radio.ini to config/radio/settings.json.')
    else
        normalizeSettings()
    end
    return true
end

--[[
    SA-MP's own bass.dll (akacross.bass). Stock SA-MP runs BASS 2.4.7.0
    (2010); Radio ships a current BASS beside its add-ons (lib/radio/bass/,
    SOURCE.json there) and installs it over the game's only when the player
    asks - /radio bass update or Settings - for the next start, keeping the
    stock file as bass.dll.bak (/radio bass restore). The status reads files,
    so it is cached until an action or a Refresh.
]]
local BASS_UPGRADE = {
    path = getWorkingDirectory() .. '\\lib\\radio\\bass\\bass.dll',
    sha256 = 'ce5e97630cf4e1ef12a9afad785683414b7504efc443766333360ad2ed142eba',
}
local bassCached
local function bassStatus(refresh)
    if not bassM then return nil end
    if refresh or not bassCached then
        local ok, st = pcall(bassM.status, BASS_UPGRADE.path)
        bassCached = ok and st or nil
    end
    return bassCached
end
local function bassText(st)
    st = st or bassStatus()
    if not st then return 'BASS status unavailable.' end
    local text = ('SA-MP runs BASS %s.'):format(bassM.format(st.loaded) or '?')
    if st.pending then
        text = text .. (' BASS %s is installed and takes effect the next time the game starts.'):format(bassM.format(st.file))
    elseif st.upgradable then
        text = text .. (' BASS %s is available: /radio bass update installs it for the next start.'):format(bassM.format(st.source))
    end
    if st.backup then text = text .. (' The stock BASS %s is kept as bass.dll.bak (/radio bass restore).'):format(bassM.format(st.backup)) end
    return text
end
local function bassAction(which)
    if not bassM then return false, 'The BASS upgrade is not available (akacross.bass is missing).' end
    local ok, msg
    if which == 'update' then ok, msg = bassM.install(BASS_UPGRADE.path, BASS_UPGRADE.sha256)
    else ok, msg = bassM.restore() end
    bassStatus(true)
    log[ok and 'info' or 'warn']('bass %s: %s', which, tostring(msg))
    return ok, msg
end

local function saveConfig()
    local _, failures = cfg:save('settings')
    if failures == 0 and ui then ui:save() end
    return failures == 0
end

-- Write pending changes now (unload, update) rather than after the quiet period.
local function flushSettings()
    cfg:flush()
end

local function resumeKey(path)
    if type(path) ~= 'string' or path == '' or core.isRemote(path) then
        return nil
    end
    local key = core.pathKey(path)
    return key ~= '' and key or nil
end

local function rememberMusicPosition(path, position, duration, explicit)
    local key = resumeKey(path)
    if not key then return end
    if resumeLastMusic ~= key then
        resumeLastMusic, resumeDirty = key, true
    end

    position, duration = tonumber(position), tonumber(duration)
    if not position or not duration or position ~= position or duration <= 0 then return end
    position = math.max(0, math.min(duration, position))
    local previous = resumePositions[key]
    if position >= duration - 2 or (explicit and position <= 2) then
        if previous ~= nil then
            resumePositions[key], resumeDirty = nil, true
            resumeCount = resumeCount - 1
        end
    elseif position > 2 and (previous == nil or math.abs(previous - position) >= 1) then
        if previous == nil then
            if resumeCount >= MAX_RESUME_POSITIONS then
                resumePositions[next(resumePositions)] = nil
            else
                resumeCount = resumeCount + 1
            end
        end
        resumePositions[key], resumeDirty = position, true
    end
end

local function loadResumeState()
    local path = cfg:path('resume')
    local fresh = not fileExists(path) and not fileExists(path .. '.bak')
    cfg:load('resume')
    if not cfg:loaded('resume') then
        report('Could not read config/radio/resume.json or its backup; resume points start empty this session.')
    end
    local saved = fresh and readLegacy(legacyResumePath) or resume
    if saved ~= resume then resumeDirty = true end
    -- Validate into a fresh table: the file is untrusted and bounded here.
    local positions = type(saved.positions) == 'table' and saved.positions or {}
    resumeLastMusic = resumeKey(saved.lastMusic)
    resumePositions, resumeCount = {}, 0
    resume.positions = resumePositions
    for path, value in pairs(positions) do
        if resumeCount >= MAX_RESUME_POSITIONS then break end
        local key, position = resumeKey(path), tonumber(value)
        if key and position and position == position and position >= 0 and position < math.huge then
            if resumePositions[key] == nil then resumeCount = resumeCount + 1 end
            resumePositions[key] = position
        end
    end
end

local function saveResumeState()
    if not resumeDirty or not cfg:loaded('resume') then return true end
    resume.lastMusic, resume.positions = resumeLastMusic or '', resumePositions
    local _, failures = cfg:save('resume')
    -- Retries happen every few seconds; report a failure once until a save succeeds.
    if failures > 0 then
        if not resumeSaveFailed then report('Could not save playback resume state; see moonloader.log.') end
        resumeSaveFailed = true
        return false
    end
    resumeDirty, resumeSaveFailed = false, false
    return true
end

local function toggleGameRadio(enabled)
    claimSet:want('game.radio', enabled)
    -- Preserve the original instruction, and only patch the version used by the old mod.
    if not enabled and not patchOriginal then return end
    local address = 5159328
    local current = mem.read(address, 4, false)
    local original, disabled = -1947628715, -1962933054
    local function signed(n)
        return n >= 2147483648 and n - 4294967296 or n
    end
    current = signed(current)
    if enabled then
        if not patchOriginal and current == original then
            patchOriginal = current
            mem.write(address, disabled, 4, true)
        elseif not patchOriginal and current ~= disabled then
            report('NoRadio is unavailable for this game executable.')
        end
    elseif patchOriginal then
        if current == disabled then
            mem.write(address, patchOriginal, 4, true)
        end
        patchOriginal = nil
    end
end

-- Downloads only fetch finite playlist/update files. Direct streams go to the audio backend.
-- Completion is handled in main(), outside the downloader's callback.
local function download(url, callback, limit, retain)
    sequence = sequence + 1
    local path = cachePath .. 'request-' .. tostring(os.time()) .. '-' .. sequence .. '.tmp'
    local request = {
        path = path,
        callback = callback,
        deadline = os.time() + 30,
        limit = limit or 1024 * 1024,
        retain = retain == true,
    }
    downloads[#downloads + 1] = request
    local ok, err = pcall(downloadUrlToFile, url, path, function(_, status)
        if terminating or request.expired then
            os.remove(path)
            return
        end
        if request.retain and status == ml.download_status.STATUS_DOWNLOADINGDATA then
            local attributes = lfs.attributes(path)
            if attributes and attributes.size > request.limit then
                request.error, request.done, request.expired = 'Artwork download exceeds the 5 MB limit.', true, true
                os.remove(path)
                return
            end
        end
        if status == ml.download_status.STATUS_ENDDOWNLOADDATA then
            request.done = true
        end
    end)
    if not ok then
        request.done, request.error = true, tostring(err)
    end
    return request
end

local function pumpDownloads()
    for i = #downloads, 1, -1 do
        local request = downloads[i]
        if request.done or request.expired or os.time() >= request.deadline then
            table.remove(downloads, i)
            local canceled = request.expired
            request.expired = true
            if canceled then os.remove(request.path) end
            local body, err, retainedPath
            if not canceled and request.done and not request.error then
                if request.retain then
                    local attributes = lfs.attributes(request.path)
                    if attributes and attributes.size <= request.limit then
                        retainedPath = request.path
                    else
                        err = 'Downloaded image is too large or unavailable.'
                    end
                else
                    body, err = readFile(request.path, request.limit)
                end
            elseif not canceled then
                err = request.error or 'Download timed out.'
            end
            if not retainedPath then
                os.remove(request.path)
            end
            if not canceled then
                request.callback(body, err, retainedPath)
            end
        end
    end
end

local function requestArtwork()
    local generation, kind, item = player.generation, player.kind, player.item
    local source, embedded
    if kind == 'music' and item then
        source, embedded = item.file, true
    elseif kind == 'radio' and item then
        source = item.artwork
    end
    if type(source) ~= 'string' or source == '' then source = nil end
    local key = table.concat({tostring(generation), kind or '', source or ''}, '\0')
    if key ~= artworkRequestKey then
        if artworkDownload and artworkDownload.request then
            artworkDownload.request.expired = true
            retireArtworkFile(artworkDownload.request.path)
        end
        if artworkDownload and artworkDownload.path then
            retireArtworkFile(artworkDownload.path)
        end
        artworkRequestKey, artworkDownload = key, nil
        artworkResolver:cancel()
        artworkState = {status = source and 'loading' or 'missing', generation = generation, key = key}
        if source and kind == 'radio' and core.isRemote(source) then
            local valid = function()
                return not terminating and player.generation == generation and artworkRequestKey == key
            end
            artworkDownload = {generation = generation, key = key}
            artworkDownload.request = download(source, function(_, err, path)
                if not valid() then
                    if path then
                        os.remove(path)
                    end
                    return
                end
                if not path then
                    artworkDownload = nil
                    artworkState = {status = 'missing', generation = generation, key = key, error = err}
                    return
                end
                temporaryArtwork[path] = true
                artworkDownload.path = path
                if not artworkResolver:request(path, generation, false) then
                    artworkState = {status = 'missing', generation = generation, key = key, error = 'Artwork check unavailable.'}
                    os.remove(path)
                    temporaryArtwork[path] = nil
                    artworkDownload = nil
                end
            end, artwork.MAX_IMAGE_BYTES, true)
        elseif source then
            if not artworkResolver:request(source, generation, embedded) then
                artworkState = {status = 'missing', generation = generation, key = key, error = 'Artwork check unavailable.'}
            end
        end
    end
    if artworkDownload and artworkDownload.generation ~= generation then artworkDownload = nil end
    local result = artworkResolver:pump(generation)
    if result and result.generation == generation then
        if result.path then
            local owned = result.identity and result.identity:sub(1, 9) == 'embedded:' or temporaryArtwork[result.path] == true
            artworkState = {status = 'ready', generation = generation, key = key, path = result.path,
                identity = kind == 'radio' and core.isRemote(source or '') and ('url:' .. source) or result.identity,
                width = result.width, height = result.height, owned = owned}
            artworkDownload = nil
        else
            local downloaded = artworkDownload and artworkDownload.path
            if downloaded then retireArtworkFile(downloaded) end
            artworkDownload = nil
            artworkState = {status = 'missing', generation = generation, key = key, error = result.error}
        end
    end
end

local function resolve(source, callback, valid, depth, seen)
    if valid and not valid() then
        return
    end
    depth, seen = depth or 0, seen or {}
    if not core.isPlaylist(source) then
        callback({source})
        return
    end
    if depth >= 4 or seen[source] then
        callback(nil, 'Playlist nesting is too deep or contains a cycle.')
        return
    end
    seen[source] = true
    local function parse(body, err)
        if valid and not valid() then
            return
        end
        if not body then
            callback(nil, err)
            return
        end
        if core.isHls(body) then
            callback({source})
            return
        end
        local entries, parseErr = core.playlist(body, source)
        if not entries then
            callback(nil, parseErr)
            return
        end
        -- Resolve nested playlists, preserving all fallback stream addresses.
        local result, index, lastError = {}, 0, nil
        local function nextEntry()
            if valid and not valid() then
                return
            end
            while index < #entries do
                index = index + 1
                if core.isPlaylist(entries[index]) then
                    resolve(entries[index], function(values, nestedErr)
                        lastError = nestedErr or lastError
                        for _, value in ipairs(values or {}) do result[#result + 1] = value end
                        nextEntry()
                    end, valid, depth + 1, core.copy(seen))
                    return
                end
                result[#result + 1] = entries[index]
            end
            callback(#result > 0 and result or nil, lastError)
        end
        nextEntry()
    end
    if core.isRemote(source) then
        download(source, parse)
    else
        parse(readFile(source, 1024 * 1024))
    end
end

player = core.player({
    load = function(source)
        return audio:load(source)
    end,
    open = function(source, callback, valid)
        audio:open(source, callback, valid)
    end,
    cancel = function()
        audio:cancel()
    end,
    release = function(handle)
        audio:release(handle)
    end,
    volume = function(handle, value)
        audio:volume(handle, value)
    end,
    action = function(handle, action)
        return audio:action(handle, action)
    end,
    status = function(handle)
        return audio:status(handle)
    end,
    position = function(handle)
        return audio:position(handle)
    end,
    length = function(handle)
        return audio:length(handle)
    end,
    seek = function(handle, seconds)
        return audio:seek(handle, seconds)
    end,
    tags = function(handle)
        return audio:tags(handle)
    end,
    backend = function(handle)
        return audio:backend(handle)
    end,
    resume = function(path)
        local key = resumeKey(path)
        return key and resumePositions[key] or nil
    end,
    remember = rememberMusicPosition,
    announce = function(title)
        if ui then
            ui:message(title)
        end
    end,
    resolve = resolve, report = report,
}, radio)

local function scan(merge)
    if scanning then return end
    scanning = true
    scanGeneration = scanGeneration + 1
    local generation, folders, previous = scanGeneration, core.copy(radio.folders), merge and library or nil
    lua_thread.create(function()
        local results, errors = core.scan(folders, lfs, previous, function()
            wait(0)
        end)
        if generation ~= scanGeneration or terminating then return end
        library, scanning = results, false
        local indexed = core.copy(library)
        for _, item in ipairs(radio.music) do indexed[#indexed + 1] = item end
        catalog:start(indexed)
        refreshLibrary()
        for _, err in ipairs(errors) do report('Folder scan: ' .. err) end
    end)
end

local function selectedKind() return radio.player.music_player == 1 and 'radio' or 'music' end
local BOOST_WARNING = 'Volume boost is on: above 100% Radio amplifies its own audio, which can distort and play '
    .. 'louder than the game. Go back to 100% or lower to turn it off.'
-- Warns once on the way above 100%; dropping back to 100% or lower re-arms it.
local function setVolume(value, step)
    if player:volume(value, step) and ui then
        ui:message(BOOST_WARNING .. (player.handle and player.backend ~= 'BASS'
            and ' MoonLoader fallback playback cannot boost and stays at 100%.' or ''), 'warn')
    end
end
-- A boost already in the settings was chosen earlier; loading it is not a new boost.
local function armBoostWarning() player.boostWarned = radio.player.volume > 1 end
local function resumeMusicIndex()
    if not resumeLastMusic then return nil end
    for index, item in ipairs(radio.music) do
        if core.pathKey(item.file) == resumeLastMusic then return index end
    end
end

-- The playback state the settings were saved with: stopped, paused or playing,
-- and which source. Taken before anything below changes the live flags.
local function savedPlayback()
    local p = radio.player
    return {stopped = p.stop ~= false, playing = p.pause_play == true, kind = p.last_kind == 'music' and 'music' or 'radio'}
end

-- Radio comes back the way it was left: a stopped player stays stopped; otherwise
-- the last source reopens, playing or paused (local music at its resume point).
local function restorePlayback(saved)
    if saved.stopped then
        radio.player.pause_play, radio.player.stop = false, true
        return
    end
    local index = radio[saved.kind == 'radio' and 'stationid' or 'musicid']
    if saved.kind == 'music' then index = resumeMusicIndex() or index end
    player:play(saved.kind, index, false, not saved.playing)
end

-- Applies settings that were just loaded or reset into `radio`.
local function applySettings()
    local saved = savedPlayback()
    player:stop()
    armBoostWarning()
    audio.output = radio.player.output_device
    refreshLibrary()
    player.kind, player.item = nil, nil
    if ui then ui:resync() end
    scanGeneration, scanning = scanGeneration + 1, false
    toggleGameRadio(radio.noradio)
    scan(false)
    restorePlayback(saved)
end

-- The release (akacross.updater): the offer-only flow every mod shares. Until
-- 2.2.1 Radio installed a newer release the moment a check found one; now it
-- offers it like every mod, and /radio update installs.
-- The in-game changelog (META-4), newest first: /radio version and the
-- "updated to" notice read it. Player-facing lines only.
local CHANGELOG = {
    ["2.2.3"] = {
        "Hides under open.mp's in-game server browser (F9) again with open.mp launcher 1.7, whose updated client it did not recognise.",
        "Uses a little less time per frame while it is on screen: the game's chat, dialog and pause state is checked up to ten times a second instead of every frame (still every frame while a menu is open).",
    },
    ["2.2.2"] = {
        "Hidden while open.mp's in-game server browser (F9) is open, so nothing draws over it; it comes back when the browser closes.",
    },
    ["2.2.1"] = {
        "A missing or damaged file is repaired from this version's own copy, never a newer one. A missing library used to stop it with an error.",
        "Hotkeys move to keybinds.json (yours are carried over) and work with mouse buttons.",
        "/radio log chooses what reaches chat.",
        "No Radio and autobind's No Radio no longer undo each other.",
        "A Menu key you can bind to open this window (unbound by default).",
        "Updates are offered, never installed on their own: Interface tab > Updates shows what an update would download, and /radio update installs it. Checking at startup is off by default.",
        "Cover art appears without a hitch: it is decoded in the background instead of pausing the game for a moment on every new cover.",
        "Every enabled audio output can be chosen in Settings > Audio output, not only Default; Default follows your system output.",
        "SA-MP's audio library can be updated from the 2010 version it ships: /radio bass shows it, /radio bass update installs the current one for your next start, /radio bass restore undoes it. Nothing changes unless you ask.",
        "The settings window costs less to keep open: library and queue rows are no longer rebuilt every frame.",
        "Menus and on-screen panels redraw only when something changes or you use them, which leaves more frames for the game; /perf shows what every akacross mod costs per frame.",
        "A key you have just bound no longer fires on the same press that bound it.",
        "Closing the game no longer releases graphics objects into a device that is shutting down (a crash on exit).",
        "The on-screen player moves and resizes only while you edit the layout (Interface tab > Edit layout for this mod, Edit all mods for every mod at once, or /layout): drag to move, scroll over it to resize, Escape or Done to finish.",
        "While the settings window is open or you edit the layout, the player shows even with Show controls off, with sample lines when nothing is loaded.",
        "Interface > Player > Match refresh rate (off by default): the player and the open menu redraw at your monitor's refresh rate instead of 30 times a second, so the scrolling title moves smoothly on a faster screen.",
        "The player has its own size: Interface tab > Player scale, apart from the window's UI scale.",
        "Its play and volume controls can sit above the title (Interface tab > Player > Controls); the player then grows upward, for one near the bottom of the screen.",
        "/radio version shows this list.",
    },
}

local release = updaterM.release{
    changeLog = CHANGELOG,
    label = 'Radio', mod = MOD_ID, repo = REPO_URL, version = VERSION_TEXT,
    scriptPath = thisScriptRef.path, command = '/radio', log = log, say = report,
    toast = function(text, kind) if ui then ui:message(text, kind) end end,
    reload = function() thisScriptRef:reload() end,
    -- the resume points save on their own schedule: write them before the swap
    beforeInstall = function() flushSettings(); saveResumeState() end,
}
release:register(cfg)

local function removeItem(kind, index)
    local list = kind == 'radio' and radio.stations or radio.music
    local field = kind == 'radio' and 'stationid' or 'musicid'
    if player.kind == kind then
        if player.item == list[index] then
            player:stop()
            player.item = nil
        elseif player.index and index < player.index then
            player.index = player.index - 1
        end
    end
    table.remove(list, index)
    if index < radio[field] then
        radio[field] = radio[field] - 1
    end
    radio[field] = math.max(1, math.min(radio[field], #list))
    player:changed(kind)
    refreshLibrary()
end

local function enqueue(item, nextTrack, play)
    local index = nextTrack and (player.kind == 'music' and (player.index or radio.musicid) + 1 or radio.musicid) or nil
    local added
    index, added = core.enqueue(radio.music, item, index, libraryView.queued)
    if added then
        player:changed('music')
        refreshLibrary()
    end
    if play then
        player:play('music', index)
    end
    return added
end

local function reorder(kind, from, to)
    local list = kind == 'radio' and radio.stations or radio.music
    local key = kind == 'radio' and 'stationid' or 'musicid'
    local active = player.kind == kind and player.item or list[radio[key]]
    radio[key] = core.reorder(list, from, to, active) or 1
    player:changed(kind)
    if kind == 'music' then
        refreshLibrary()
    end
end

-- What each hotkey does; polled every frame through the bind set (which also
-- reads mouse buttons) instead of matched in onWindowMessage as before 2.2.1.
local keyFunctions = {
    play_pause = function() player:toggle(player.kind or selectedKind()) end,
    next = function() player:step(1, player.kind or selectedKind()) end,
    previous = function() player:previous(player.kind or selectedKind()) end,
    volume_up = function() setVolume(radio.player.volume + 0.05, true) end,
    volume_down = function() setVolume(radio.player.volume - 0.05, true) end,
    mute = function() player:mute() end,
}
-- Radio's own gate on top of the set's: ready, and not shutting down.
local function hotkeysAllowed() return ready and not terminating end

function main()
    createDirectory(getWorkingDirectory() .. '/config')
    createDirectory(cachePath)
    createDirectory(getWorkingDirectory() .. '/resource/audio/radio/artwork')
    loadSettings()
    armBoostWarning()
    loadResumeState()
    refreshLibrary()
    -- config and library work above needs no SA-MP; nothing below runs without it
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end
    while not isSampAvailable() do wait(100) end
    audio:initialize()
    audio.output = radio.player.output_device
    -- One notice per outdated BASS version, never repeated for the same one.
    if bassM then pcall(bassM.tidy) end   -- what an earlier install or restore moved aside
    do
        local st = bassStatus()
        local seen = st and bassM.format(st.loaded)
        if st and st.outdated and st.upgradable and not st.pending and radio.player.bass_notice ~= seen then
            report(('SA-MP\'s audio library is BASS %s; Radio\'s HLS and WebM decoders recommend 2.4.13 or later. '
                .. '/radio bass update installs BASS %s for the next start (Settings > Playback); /radio bass restore undoes it.')
                :format(seen, bassM.format(st.source)))
            radio.player.bass_notice = seen
        end
    end
    ui = uiM.new{
        bindSet = bindSet,   -- the hotkeys' editor rows, drawn on the Settings tab
        release = release,   -- the update banner, section and window
        outputs = function()
            return audio:outputs()
        end,
        decoders = function()
            return audio.decoders
        end,
        bass = bassM and {
            status = bassStatus, format = bassM.format, text = bassText,
            update = function() return bassAction('update') end,
            restore = function() return bassAction('restore') end,
        } or nil,
        selectOutput = function(key)
            local ok, err = audio:selectOutput(key, player.handle)
            if ok then
                radio.player.output_device = key
            else
                ui:message(err, 'error')
            end
            return ok
        end,
        version = VERSION_TEXT, player = player, config = cfg,
        artwork = function()
            return artworkState
        end,
        artworkConsumed = function(state)
            if state and state.owned and state.path then
            retireArtworkFile(state.path)
            state.owned = false
            end
        end,
        radio = function()
            return radio
        end,
        ready = function()
            return ready and not terminating
        end,
        library = function(query, album, sort)
            return libraryView:filter(query, album, sort)
        end,
        albums = function()
            return libraryView.albums
        end,
        track = trackOf,
        -- what the menu's cached row text depends on: the library and its tags,
        -- and the durations learned while playing
        textRevision = function()
            return libraryRevision * 65536 + player.durationRevision
        end,
        indexing = function()
            return catalog.completed, catalog.total, catalog.job ~= nil, catalog.error
        end,
        formatTime = core.formatTime, text = audioM.text,
        scanning = function()
            return scanning
        end,
        selectedKind = selectedKind, scan = scan, remove = removeItem,
        toggleGameRadio = toggleGameRadio, save = saveConfig,
        enqueue = enqueue, reorder = reorder,
        addAll = function(query, album, sort)
            local visible = libraryView:filter(query, album, sort)
            for _, item in ipairs(visible) do core.enqueue(radio.music, item, nil, libraryView.queued) end
            player:changed('music')
            refreshLibrary()
        end,
        playAll = function(query, album, sort)
            local visible = libraryView:filter(query, album, sort)
            local first
            for _, item in ipairs(visible) do
                local index = core.enqueue(radio.music, item, nil, libraryView.queued)
                first = first or index
            end
            player:changed('music')
            refreshLibrary()
            if first then player:play('music', first) end
        end,
        clearQueue = function()
            if player.kind == 'music' then
                player:stop()
                player.item = nil
            end
            radio.music, radio.musicid = {}, 1
            player:changed('music')
            refreshLibrary()
        end,
        shuffleQueue = function()
            local item = player.kind == 'music' and player.item or radio.music[radio.musicid]
            core.shuffle(radio.music)
            radio.musicid = core.indexOf(radio.music, item) or 1
            player:changed('music')
            refreshLibrary()
        end,
        queueSummary = function()
            if queueSummaryCache and queueSummaryCache.revision == player.durationRevision then
                return #radio.music, queueSummaryCache.total, queueSummaryCache.known
            end
            local total, known = 0, 0
            for _, item in ipairs(radio.music) do
                local duration = player.durations[core.pathKey(item.file)] or core.track(item, catalog.records).duration
                if duration == 0 then duration = nil end
                if duration then total, known = total + duration, known + 1 end
            end
            queueSummaryCache = {revision = player.durationRevision, total = total, known = known}
            return #radio.music, total, known
        end,
        duration = function(item)
            local track = trackOf(item)
            local duration = player.durations[track.key] or track.duration
            return duration > 0 and duration or nil
        end,
        clearLibrary = function()
            scanGeneration, scanning, library = scanGeneration + 1, false, {}
            catalog:cancel()
            refreshLibrary()
        end,
        setShuffle = function()
            radio.player.shuffle = not radio.player.shuffle
            player.order = nil
        end,
        cycleRepeat = function()
            radio.player.repeat_mode = ({off = 'all', all = 'one', one = 'off'})[radio.player.repeat_mode]
        end,
        seek = function(seconds)
            return player:seek(seconds)
        end,
        skip = function(delta)
            return player:seek(player.elapsed + delta)
        end,
        previous = function()
            player:previous(player.kind or selectedKind())
        end,
        next = function()
            player:step(1, player.kind or selectedKind())
        end,
        playPause = function()
            player:toggle(player.kind or selectedKind())
        end,
        stop = function()
            player:stop()
        end,
        play = function(kind, index)
            player:play(kind, index)
        end,
        backgroundPlay = function()
            player:focus(player.focused)
        end,
        mute = function()
            player:mute()
        end,
        setVolume = setVolume, maxVolume = core.MAX_VOLUME,
        reload = function()
            if loadSettings() then
                applySettings()
                ui:reload()
                ui:message('Settings reloaded.', 'success')
            end
        end,
        reset = function()
            cfg:reset('settings')
            bindSet:reset()   -- cjc cannot reset binds; the set restores its own
            normalizeSettings()
            applySettings()
            ui:reset()
            if saveConfig() then ui:message('Settings reset to defaults.', 'warn') end
        end,
    }
    -- akacross.commands remembers what this instance registered: termination
    -- hands back only those.
    for _, name in ipairs(chatCommands) do
        local function command(params)
            params = params or ''
            -- `/radio log [level|area]`: what reaches chat (akacross.log)
            local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
            if logArgs then log.reply(logArgs, ('/%s log'):format(name)) return end
            -- `/radio bass [update|restore]`: SA-MP's bass.dll (akacross.bass)
            local bassArgs = params:match('^%s*[Bb][Aa][Ss][Ss]%f[%A]%s*(.-)%s*$')
            if bassArgs then
                local which = bassArgs:lower()
                if which == 'update' or which == 'restore' then
                    local _, msg = bassAction(which)
                    report(msg)
                else
                    report(bassText(bassStatus(true)))
                end
                return
            end
            if release:command(params) then return end   -- /radio update
            ui:toggle()
        end
        if not cmdM.register(name, command) then
            report(('Could not register /%s: command already exists'):format(name))
        end
    end
    ready = true
    log.info('ready - /radio, /stations, /music, /radio update, /radio log')
    -- a config file the schema had to reset was backed up first; say where
    for _, note in ipairs(cfg:notes()) do report(note) end
    toggleGameRadio(radio.noradio)
    scan(false)
    release:start()   -- the post-update notice, then the startup check when it is turned on
    restorePlayback(savedPlayback())
    local lastPoll, lastResumeSave = 0, 0
    -- What the background advancer was given, and for which playing state.
    local upcoming, watched = {}, nil
    local nextBeat = 0
    -- Each step is its own nested /perf row (thread:radio/<step>), so a spike
    -- in the loop is pinned on the step that caused it. Off, a step is one
    -- flag check and a call. The steps are made once, not per frame.
    local perfOk, perfM = pcall(require, 'akacross.perf')
    local timed = (perfOk and type(perfM) == 'table' and perfM.timed)
        or function(_, fn, ...) return fn(...) end
    local function hotkeys() bindSet:poll(keyFunctions, hotkeysAllowed) end
    local function claims() claimSet:tick() end   -- claims refresh every 2 s
    local function beat()
        -- First, so nothing below acts on a stream the advancer replaced while frozen.
        local adopted, step = audio:beat(radio.player.muted and 0 or radio.player.volume)
        if adopted then player:adopt(adopted, step, upcoming); watched = nil end
    end
    local function watch()
        local signature = player.kind == 'music' and player.handle and player.handle.backend == 'BASS'
            and table.concat({tostring(player.handle.id), tostring(player.listRevision), radio.player.repeat_mode,
                tostring(radio.player.shuffle), tostring(radio.musicid)}, '|') or nil
        if signature ~= watched then
            watched, upcoming = signature, signature and player:upcoming(200) or {}
            local paths = {}
            for i, item in ipairs(upcoming) do paths[i] = item.file end
            if signature then audio:watch(player.handle, paths, radio.player.muted and 0 or radio.player.volume)
            else audio:unwatch() end
        end
    end
    local function streams() audio:pump() end
    local function library() if catalog:pump() then refreshLibrary() end end
    local function poll()
        local now = getGameTimer()
        if now < lastPoll or now - lastPoll >= 500 then
            player:poll()
            lastPoll = now
        end
    end
    local function config() cfg:poll(getGameTimer()) end
    local function resumeSave()
        local now = getGameTimer()
        if resumeDirty and (now < lastResumeSave or now - lastResumeSave >= 5000) then
            saveResumeState()
            lastResumeSave = now
        end
    end
    local function artworkStep()
        requestArtwork()
        for path, state in pairs(temporaryArtwork) do
            if state == 'retired' then retireArtworkFile(path) end
        end
    end
    local function chat()
        if isSampAvailable() then
            for _, message in ipairs(messages) do
                say(message)
                ui:message(message)
            end
            messages = {}
        end
    end
    while true do
        -- Every frame for the hotkeys (a press lasts one); the rest of the loop
        -- keeps its 50 ms beat.
        wait(0)
        timed('thread:radio/hotkeys', hotkeys)
        timed('thread:radio/claims', claims)
        local clock = os.clock()
        if clock >= nextBeat then
            nextBeat = clock + 0.05
            timed('thread:radio/beat', beat)
            timed('thread:radio/watch', watch)
            timed('thread:radio/downloads', pumpDownloads)
            timed('thread:radio/streams', streams)
            timed('thread:radio/library', library)
            timed('thread:radio/poll', poll)
            timed('thread:radio/config', config)
            timed('thread:radio/resume', resumeSave)
            timed('thread:radio/artwork', artworkStep)
            timed('thread:radio/chat', chat)
        end
    end
end

function onWindowMessage(message, key, extra)
    if message == wm.WM_KILLFOCUS then
        player:focus(false)
    elseif message == wm.WM_SETFOCUS then
        player:focus(true)
    end
    -- An armed rebind takes the key first (Escape included: it cancels the
    -- rebind rather than closing the menu).
    if bindSet:message(message, key) then return end
    if ui and ui:onWindowMessage(message, key, extra) then return end
end

function sampev.onPlayAudioStream()
    if player.handle or player.state == 'loading' then
        return false
    end
end

-- Another script came up (autobind): re-read the claims now.
function onScriptLoad() claimSet:loaded() end

function onScriptTerminate(script, quitGame)
    if script ~= thisScriptRef then return end
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
    if ui then
        ui:shutdown()
    end
    pcall(function() cfg:flush() end)   -- what is pending; file I/O, safe on quit too
    player:stop()
    saveResumeState()
    catalog:cancel()
    audio:shutdown()
    artworkResolver:cancel()
    for path in pairs(temporaryArtwork) do
        os.remove(path)
    end
    toggleGameRadio(false)
    claimSet:shutdown()   -- after the patch is restored: game.radio goes back to autobind
    for _, request in ipairs(downloads) do
        request.expired = true
        os.remove(request.path)
    end
end
