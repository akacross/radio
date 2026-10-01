-- SPDX-License-Identifier: GPL-3.0-only
script_name('Radio')
script_author('akacross')
script_url('http://akacross.net/')

local VERSION, VERSION_TEXT = 2.2, '2.2.0'
local ml = require 'moonloader'
local lfs = require 'lfs'
local mem = require 'memory'
local wm = require 'windows.message'
local sampev = require 'samp.events'
local uiM = require 'radio.ui'
local chatM = require 'akacross.chat'
local say, log = chatM.helpers('Radio', 'radio')
local core = require 'radio.core'
local artwork = require 'radio.artwork'
local catalog = require('radio.catalog').new()
local artworkResolver = artwork.resolver()
local audio = require('radio.audio').new{log = log}
local configPath = getWorkingDirectory() .. '/config/radio.ini'
local resumePath = getWorkingDirectory() .. '/config/radio-resume.json'
local cachePath = getWorkingDirectory() .. '/resource/audio/radio/pls/'
local updateURL = 'https://gitlab.com/akacross/radio/-/raw/main/'
local defaults = {
    toggle = true, autosave = false, autoupdate = false, noradio = false,
    imgui = {pos = {3, 223}, size = {84, 25}, color = {0}},
    folders = {{name = 'default location', folder = getWorkingDirectory() .. '/resource/audio/radio'}},
    musicid = 1, music = {}, stationid = 1,
    stations = {
        {station = 'https://hzgaming.net/horizonfm/radio.pls', name = 'HZG radio'},
        {station = 'https://akacross.com/akacross.pls', name = 'akacross radio'},
        {station = 'http://pulseedm.cdnstream1.com:8124/1373_128', name = 'PulseDEM'},
        {station = 'http://stream.dancewave.online:8080/dance.mp3.m3u', name = 'Dance Wave'},
    },
    player = {music_player = 1, autoplay = false, pause_play = false, stop = false, volume = 1,
        output_device = '', advance = true, background_play = false, muted = false, announce = true, repeat_mode = 'all', shuffle = false},
    hotkeys = {},
}
for _, name in ipairs({'play_pause', 'next', 'previous', 'volume_up', 'volume_down', 'mute'}) do
    defaults.hotkeys[name] = {Keys = {}, Types = {}, enabled = true}
end
local radio = core.copy(defaults)
local ready, terminated, scanning, updating = false, false, false, false
local library, downloads, messages = {}, {}, {}
local chatCommands, registeredCommands = {'radio', 'stations', 'music'}, {}
local resumePositions, resumeLastMusic, resumeDirty = {}, nil, false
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
local function refreshLibrary()
    libraryView:update(library, radio.music, catalog.records)
    queueSummaryCache = nil
end
refreshLibrary()

local function report(message)
    log(tostring(message))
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

-- Stage writes beside their destination; keep the previous file as a recovery copy.
local function writeFile(path, body)
    local file, err = io.open(path .. '.tmp', 'wb')
    if not file then
        return nil, err
    end
    local ok, writeErr = file:write(body)
    local closed, closeErr = file:close()
    if not ok or not closed then
        os.remove(path .. '.tmp')
        return nil, writeErr or closeErr
    end
    local existed = doesFileExist(path)
    if existed then
        os.remove(path .. '.bak')
        local moved, moveErr = os.rename(path, path .. '.bak')
        if not moved then
            os.remove(path .. '.tmp')
            return nil, moveErr
        end
    end
    local replaced, replaceErr = os.rename(path .. '.tmp', path)
    if not replaced and existed then
        os.rename(path .. '.bak', path)
    end
    return replaced, replaceErr
end

local function saveConfig()
    local ok, body = pcall(encodeJson, radio, false)
    if not ok then
        report('Could not encode settings: ' .. tostring(body))
        return false
    end
    local saved, err = writeFile(configPath, body)
    if not saved then
        report('Could not save settings: ' .. tostring(err))
    end
    if saved and ui then
        ui:save()
    end
    return saved
end

local function readConfig()
    if not doesFileExist(configPath) and not doesFileExist(configPath .. '.bak') then
        return core.copy(defaults), true
    end
    local failure
    for _, path in ipairs({configPath, configPath .. '.bak'}) do
        local body, err = readFile(path, 4 * 1024 * 1024)
        local ok, value = false, nil
        if body then ok, value = pcall(decodeJson, body) end
        if ok and type(value) == 'table' then
            if path ~= configPath then
                report('Recovered settings from radio.ini.bak; Save to restore radio.ini.')
            end
            return core.normalize(value, defaults)
        end
        failure = failure or err or value
    end
    report('Could not read settings or their backup; existing files were left intact: ' .. tostring(failure))
    return nil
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
    -- A crash between the staged renames leaves only the .bak; recover it like settings.
    local saved, failure
    for _, path in ipairs({resumePath, resumePath .. '.bak'}) do
        if doesFileExist(path) then
            local body, err = readFile(path, 4 * 1024 * 1024)
            local ok, value = false, nil
            if body then ok, value = pcall(decodeJson, body) end
            if ok and type(value) == 'table' then saved = value; break end
            failure = failure or err or value or 'invalid data'
        end
    end
    if not saved then
        if failure then report('Could not read playback resume state: ' .. tostring(failure)) end
        return
    end
    resumeLastMusic = resumeKey(saved.lastMusic)
    if type(saved.positions) ~= 'table' then return end
    for path, value in pairs(saved.positions) do
        if resumeCount >= MAX_RESUME_POSITIONS then break end
        local key, position = resumeKey(path), tonumber(value)
        if key and position and position == position and position >= 0 and position < math.huge then
            if resumePositions[key] == nil then resumeCount = resumeCount + 1 end
            resumePositions[key] = position
        end
    end
end

local function saveResumeState()
    if not resumeDirty then return true end
    -- Retries happen every few seconds; report a failure once until a save succeeds.
    local function failed(message)
        if not resumeSaveFailed then report(message) end
        resumeSaveFailed = true
        return false
    end
    local ok, body = pcall(encodeJson, {lastMusic = resumeLastMusic, positions = resumePositions}, false)
    if not ok or type(body) ~= 'string' then
        return failed('Could not encode playback resume state: ' .. tostring(body))
    end
    if #body > 4 * 1024 * 1024 then
        return failed('Playback resume state is too large to save.')
    end
    local saved, err = writeFile(resumePath, body)
    if not saved then
        return failed('Could not save playback resume state: ' .. tostring(err))
    end
    resumeDirty, resumeSaveFailed = false, false
    return true
end

local function toggleGameRadio(enabled)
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
        if terminated or request.expired then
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
                return not terminated and player.generation == generation and artworkRequestKey == key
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
        if generation ~= scanGeneration or terminated then return end
        library, scanning = results, false
        local indexed = core.copy(library)
        for _, item in ipairs(radio.music) do indexed[#indexed + 1] = item end
        catalog:start(indexed)
        refreshLibrary()
        for _, err in ipairs(errors) do report('Folder scan: ' .. err) end
    end)
end

local function selectedKind() return radio.player.music_player == 1 and 'radio' or 'music' end
local function resumeMusicIndex()
    if not resumeLastMusic then return nil end
    for index, item in ipairs(radio.music) do
        if core.pathKey(item.file) == resumeLastMusic then return index end
    end
end

local function startAutoplay()
    local kind = selectedKind()
    local index = radio[kind == 'radio' and 'stationid' or 'musicid']
    if kind == 'music' then index = resumeMusicIndex() or index end
    player:play(kind, index)
end

local function replaceConfig(value)
    player:stop()
    radio, player.config = value, value
    audio.output = radio.player.output_device
    refreshLibrary()
    player.kind, player.item = nil, nil
    if ui then ui:resync() end
    scanGeneration, scanning = scanGeneration + 1, false
    toggleGameRadio(radio.noradio)
    scan(false)
    if radio.player.autoplay then
        startAutoplay()
    else
        radio.player.pause_play, radio.player.stop = false, true
    end
end

local function updateScript()
    if updating then
        return
    end
    updating = true
    report('Checking for updates...')
    download(updateURL .. 'radio.txt', function(body, err)
        local version = body and tonumber(body:match('version:%s*([%d%.]+)'))
        if not version then
            updating = false
            report('Update check failed: ' .. tostring(err or 'invalid version'))
            return
        end
        if version <= VERSION then
            updating = false
            report('Radio is up to date.')
            return
        end
        download(updateURL .. 'radio.lua', function(source, downloadErr)
            updating = false
            if not source then
                report('Update failed: ' .. tostring(downloadErr))
                return
            end
            local compiled, compileErr = loadstring(source, '@radio-update')
            if not compiled then
                report('Update failed validation: ' .. tostring(compileErr))
                return
            end
            if radio.autosave and not saveConfig() then
                return
            end
            local ok, writeErr = writeFile(thisScript().path, source)
            if not ok then
                report('Update failed: ' .. tostring(writeErr))
                return
            end
            thisScript():reload()
        end)
    end)
end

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

function main()
    createDirectory(getWorkingDirectory() .. '/config')
    createDirectory(cachePath)
    createDirectory(getWorkingDirectory() .. '/resource/audio/radio/artwork')
    local value, missing = readConfig()
    if value then radio, player.config = value, value end
    loadResumeState()
    refreshLibrary()
    if missing then saveConfig() end
    repeat wait(100) until isSampAvailable()
    audio:initialize()
    audio.output = radio.player.output_device
    ui = uiM.new{
        outputs = function()
            return audio:outputs()
        end,
        selectOutput = function(key)
            local ok, err = audio:selectOutput(key, player.handle)
            if ok then
                radio.player.output_device = key
            else
                ui:message(err, 'error')
            end
            return ok
        end,
        version = VERSION_TEXT, player = player,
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
            return ready and not terminated
        end,
        library = function(query, album, sort)
            return libraryView:filter(query, album, sort)
        end,
        albums = function()
            return libraryView.albums
        end,
        track = function(item)
            return core.track(item, catalog.records)
        end,
        indexing = function()
            return catalog.completed, catalog.total, catalog.job ~= nil, catalog.error
        end,
        formatTime = core.formatTime, text = require('radio.audio').text,
        scanning = function()
            return scanning
        end,
        updating = function()
            return updating
        end,
        selectedKind = selectedKind, scan = scan, remove = removeItem,
        toggleGameRadio = toggleGameRadio, update = updateScript, save = saveConfig,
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
            local duration = player.durations[core.pathKey(item.file)] or core.track(item, catalog.records).duration
            return duration > 0 and duration or nil
        end,
        clearLibrary = function()
            scanGeneration, scanning, library = scanGeneration + 1, false, {}
            catalog:cancel()
            refreshLibrary()
        end,
        setHotkeys = function(binds)
            radio.hotkeys = binds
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
        setVolume = function(value)
            player:volume(value)
        end,
        reload = function()
            local value = readConfig()
            if value then
                replaceConfig(value)
                ui:reload()
                ui:message('Settings reloaded.', 'success')
            end
        end,
        reset = function()
            replaceConfig(core.copy(defaults))
            ui:reset()
            if saveConfig() then ui:message('Settings reset to defaults.', 'warn') end
        end,
    }
    local function command() ui:toggle() end
    -- Remember what this instance registered: termination may only remove those.
    for _, name in ipairs(chatCommands) do
        local ok, registered = pcall(sampRegisterChatCommand, name, command)
        if ok and registered ~= false then
            registeredCommands[#registeredCommands + 1] = name
        else
            report(('Could not register /%s: %s'):format(name, ok and 'command already exists' or tostring(registered)))
        end
    end
    ready = true
    toggleGameRadio(radio.noradio)
    scan(false)
    if radio.autoupdate then updateScript() end
    if radio.player.autoplay then
        startAutoplay()
    else
        radio.player.pause_play, radio.player.stop = false, true
    end
    local lastPoll, lastResumeSave = 0, 0
    while true do
        wait(50)
        pumpDownloads()
        audio:pump()
        if catalog:pump() then refreshLibrary() end
        local now = getGameTimer()
        if now < lastPoll or now - lastPoll >= 500 then
            player:poll()
            lastPoll = now
        end
        if resumeDirty and (now < lastResumeSave or now - lastResumeSave >= 5000) then
            saveResumeState()
            lastResumeSave = now
        end
        requestArtwork()
        for path, state in pairs(temporaryArtwork) do
            if state == 'retired' then retireArtworkFile(path) end
        end
        if isSampAvailable() then
            for _, message in ipairs(messages) do
                say(message)
                ui:message(message)
            end
            messages = {}
        end
    end
end

function onWindowMessage(message, key, extra)
    if message == wm.WM_KILLFOCUS then
        player:focus(false)
    elseif message == wm.WM_SETFOCUS then
        player:focus(true)
    end
    if ui and ui:onWindowMessage(message, key, extra) then return end
    local mouseKey = ({[513] = 1, [516] = 2, [519] = 4})[message]
    if message == 523 then
        mouseKey = require('bit').rshift(key, 16) == 1 and 5 or 6
    end
    if not mouseKey and message ~= 256 and message ~= 260 then return end
    if mouseKey then key = mouseKey end
    if not ready or terminated or sampIsChatInputActive() or sampIsDialogActive() or isPauseMenuActive()
        or (ui and ui:inputBlocked()) then return end
    if not mouseKey and extra and require('bit').band(extra, 0x40000000) ~= 0 then return end
    local actions = {
        play_pause = function()
            player:toggle(player.kind or selectedKind())
        end,
        next = function()
            player:step(1, player.kind or selectedKind())
        end,
        previous = function()
            player:previous(player.kind or selectedKind())
        end,
        volume_up = function()
            player:volume(radio.player.volume + 0.05)
        end,
        volume_down = function()
            player:volume(radio.player.volume - 0.05)
        end,
        mute = function()
            player:mute()
        end,
    }
    for name, bind in pairs(radio.hotkeys) do
        if bind.enabled and #bind.Keys > 0 and bind.Keys[#bind.Keys] == key then
            local matched = true
            for i = 1, #bind.Keys - 1 do
                if not isKeyDown(bind.Keys[i]) then
                    matched = false
                end
            end
            if matched then
                actions[name]()
                break
            end
        end
    end
end

function sampev.onPlayAudioStream()
    if player.handle or player.state == 'loading' then
        return false
    end
end

function onScriptTerminate(script)
    if script ~= thisScript() then
        return
    end
    terminated = true
    for _, name in ipairs(registeredCommands) do
        pcall(sampUnregisterChatCommand, name)
    end
    registeredCommands = {}
    if ui then
        ui:shutdown()
    end
    if ready and radio.autosave then
        saveConfig()
    end
    player:stop()
    saveResumeState()
    catalog:cancel()
    audio:shutdown()
    artworkResolver:cancel()
    for path in pairs(temporaryArtwork) do
        os.remove(path)
    end
    toggleGameRadio(false)
    for _, request in ipairs(downloads) do
        request.expired = true
        os.remove(request.path)
    end
end
