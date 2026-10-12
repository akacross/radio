-- SPDX-License-Identifier: GPL-3.0-only
-- Radio's host-testable configuration, library and stream lifecycle.
-- Volume is the slider level: 1 is 100%, above it is boost (audio.lua maps it to gain).
local M = {MAX_VOLUME = 1.5}
local formats = {}
for ext in ('mp3 mp4 wav m4a flac m4r ogg mp2 amr wma aac aiff opus webm mka'):gmatch('%S+') do formats[ext] = true end

function M.copy(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for k, v in pairs(value) do result[k] = M.copy(v) end
    return result
end

local function number(value, fallback, low, high)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return fallback end
    return math.max(low, math.min(high, value))
end

function M.normalize(value, defaults)
    local function merge(source, template)
        local result = M.copy(template)
        if type(source) ~= 'table' then return result end
        for key, fallback in pairs(template) do
            if type(fallback) == 'table' then
                result[key] = merge(source[key], fallback)
            elseif type(source[key]) == type(fallback) then
                result[key] = source[key]
            end
        end
        return result
    end
    local result = merge(value, defaults)
    value = type(value) == 'table' and value or {}
    -- Lists must replace defaults, including intentionally empty lists.
    for key, field in pairs({stations = 'station', music = 'file', folders = 'folder'}) do
        result[key] = {}
        local list = type(value[key]) == 'table' and value[key] or defaults[key]
        for _, item in ipairs(list) do
            if type(item) == 'table' and type(item[field]) == 'string' and item[field] ~= '' then
                local normalized = {
                    [field] = item[field], name = type(item.name) == 'string' and item.name or item[field]
                }
                if key == 'stations' and type(item.artwork) == 'string' and #item.artwork <= 2048 then
                    normalized.artwork = item.artwork
                end
                result[key][#result[key] + 1] = normalized
            end
        end
    end
    result.stationid = math.floor(number(result.stationid, 1, 1, math.max(1, #result.stations)))
    result.musicid = math.floor(number(result.musicid, 1, 1, math.max(1, #result.music)))
    result.player.music_player = math.floor(number(result.player.music_player, 1, 1, 4))
    result.player.volume = number(result.player.volume, 1, 0, M.MAX_VOLUME)
    if type(result.player.output_device) ~= 'string' or #result.player.output_device > 2048 then result.player.output_device = '' end
    local modes = {off = true, all = true, one = true}
    if not modes[result.player.repeat_mode] then result.player.repeat_mode = 'all' end
    for _, key in ipairs({'muted', 'shuffle', 'background_play'}) do
        if type(result.player[key]) ~= 'boolean' then result.player[key] = false end
    end
    if type(result.player.announce) ~= 'boolean' then result.player.announce = true end
    -- Which source to bring back on startup; older files infer it from the tab.
    local savedKind = type(value.player) == 'table' and value.player.last_kind
    if savedKind ~= 'radio' and savedKind ~= 'music' then
        result.player.last_kind = result.player.music_player == 1 and 'radio' or 'music'
    end
    if type(result.player.advance) ~= 'boolean' then result.player.advance = true end
    for i = 1, 2 do result.imgui.pos[i] = number(result.imgui.pos[i], defaults.imgui.pos[i], -10000, 10000) end
    return result
end

function M.pathKey(path) return path:gsub('\\', '/'):gsub('/+$', ''):lower() end

function M.isRemote(source) return source:lower():match('^https?://') ~= nil end
function M.isPlaylist(source)
    -- Match the final extension of the path, not a dot in the host name.
    local ext = source:lower():gsub('[?#].*$', ''):match('%.([^./\\]+)$')
    return ext == 'pls' or ext == 'm3u' or ext == 'm3u8'
end

-- An HLS media or master playlist is a stream in itself, played by BASSHLS from its URL.
function M.isHls(body) return body:find('#EXT%-X%-') ~= nil end
function M.playlist(body, base)
    local entries, indexed = {}, {}
    body = body:gsub('^\239\187\191', '')
    if body:find('#EXT%-X%-') then return nil, 'HLS playlists are not supported by this player.' end
    local pls = body:lower():find('%[playlist%]') ~= nil
    for line in body:gmatch('[^\r\n]+') do
        line = line:match('^%s*(.-)%s*$')
        local id, source = line:match('^[Ff][Ii][Ll][Ee](%d+)%s*=%s*(.-)%s*$')
        if id then
            indexed[#indexed + 1] = {id = tonumber(id), source = source}
        elseif not pls and line ~= '' and not line:match('^[#;]') then
            entries[#entries + 1] = line
        end
    end
    if #indexed > 0 then
        table.sort(indexed, function(a, b) return a.id < b.id end)
        entries = {}
        for _, entry in ipairs(indexed) do entries[#entries + 1] = entry.source end
    end
    local resolved = {}
    for _, source in ipairs(entries) do
        if source ~= '' then
            if M.isRemote(base) and not M.isRemote(source) then
                local scheme, host = base:match('^(%a+)://([^/?#]+)')
                if source:sub(1, 2) == '//' then source = scheme .. ':' .. source
                elseif source:sub(1, 1) == '/' then source = scheme .. '://' .. host .. source
                else
                    local path = base:gsub('[?#].*$', ''):match('^%a+://[^/]+(/.*)$') or '/'
                    source = scheme .. '://' .. host .. (path:match('^(.*/)') or '/') .. source
                end
            elseif not M.isRemote(base) and not M.isRemote(source)
                and not source:match('^%a:') and not source:match('^[/\\]') then
                source = (base:match('^(.+[/\\])') or '') .. source
            end
            resolved[#resolved + 1] = source
        end
    end
    if #resolved == 0 then return nil, 'The playlist contains no audio sources.' end
    return resolved
end

-- Iterative traversal avoids recursion limits. Key by full path to retain duplicate names.
function M.scan(folders, fs, previous, yieldScan)
    local result, files, visited, pending, errors = {}, {}, {}, {}, {}
    local key = M.pathKey
    for _, item in ipairs(previous or {}) do
        result[#result + 1] = item
        files[key(item.file)] = true
    end
    for _, folder in ipairs(folders) do pending[#pending + 1] = folder.folder end
    local steps = 0
    while #pending > 0 do
        local path = table.remove(pending)
        if not visited[key(path)] then
            visited[key(path)] = true
            local ok, err = pcall(function()
                for name in fs.dir(path) do
                    if name ~= '.' and name ~= '..' then
                        local full = path:gsub('[/\\]+$', '') .. '/' .. name
                        local mode = fs.symlinkattributes(full, 'mode')
                        if mode == 'directory' then pending[#pending + 1] = full
                        elseif mode == 'file' and formats[(name:match('%.([^%.]+)$') or ''):lower()] and not files[key(full)] then
                            files[key(full)] = true
                            result[#result + 1] = {file = full, name = name}
                        end
                        steps = steps + 1
                        if yieldScan and steps % 100 == 0 then yieldScan() end
                    end
                end
            end)
            if not ok then errors[#errors + 1] = path .. ': ' .. tostring(err) end
        end
    end
    table.sort(result, function(a, b)
        local x, y = a.name:lower(), b.name:lower()
        return x == y and a.file < b.file or x < y
    end)
    return result, errors
end

function M.formatTime(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    if seconds >= 3600 then return ('%d:%02d:%02d'):format(math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60) end
    return ('%d:%02d'):format(math.floor(seconds / 60), seconds % 60)
end

function M.basename(path) return (path:match('([^/\\]+)$') or path):gsub('%.[^%.]+$', '') end

local function readable(value)
    return value:gsub('_', ' '):gsub('%s+', ' '):match('^%s*(.-)%s*$')
end
function M.track(item, records)
    local tags = (records or {})[M.pathKey(item.file)] or {}
    local folder = item.file:gsub('\\', '/'):match('^(.*)/[^/]+$') or ''
    local title = readable(M.basename(item.file)):gsub('^%d+[%s%.%-]+', '')
    local artist, song = title:match('^(.-)%s+%-%s+(.+)$')
    return {title = tags.title or song or title, artist = tags.artist or artist or 'Unknown artist',
        album = tags.album or readable(folder:match('([^/]+)$') or 'Unsorted music'),
        album_artist = tags.album_artist, album_key = M.pathKey(folder),
        track = tonumber(tostring(tags.track or ''):match('^%d+')) or tonumber(M.basename(item.file):match('^%d+')) or 0,
        disc = tonumber(tostring(tags.disc or ''):match('^%d+')) or 1,
        duration = tonumber(tags.duration) or 0, format = (item.file:match('%.([^%.]+)$') or 'audio'):upper()}
end
function M.libraryView()
    local view = {available = {}, queued = {}, visible = {}, total = 0, albums = {}, tracks = {}}
    function view:update(library, queue, records)
        self.queued, self.available, self.total, self.query = {}, {}, #library, nil
        self.albums, self.tracks = {}, {}
        local albums = {}
        for i, item in ipairs(queue) do self.queued[M.pathKey(item.file)] = i end
        for _, item in ipairs(library) do
            local key = M.pathKey(item.file)
            local track = M.track(item, records)
            self.tracks[key] = track
            if not self.queued[key] then
                self.available[#self.available + 1] = item
                local album = albums[track.album_key]
                if not album then
                    album = {key = track.album_key, name = track.album, artist = track.album_artist or track.artist, count = 0}
                    albums[track.album_key] = album; self.albums[#self.albums + 1] = album
                elseif album.artist ~= (track.album_artist or track.artist) then album.artist = 'Various artists' end
                album.count = album.count + 1
            end
        end
        table.sort(self.albums, function(a, b) return a.name:lower() < b.name:lower() end)
    end
    function view:filter(query, album, sort)
        query, album, sort = (query or ''):lower(), album or '', sort or 'album'
        if query ~= self.query or album ~= self.album or sort ~= self.sort then
            self.query, self.album, self.sort, self.visible = query, album, sort, {}
            for _, item in ipairs(self.available) do
                local track = self.tracks[M.pathKey(item.file)]
                local haystack = (track.title .. ' ' .. track.artist .. ' ' .. track.album .. ' ' .. item.name):lower()
                if (album == '' or track.album_key == album) and haystack:find(query, 1, true) then self.visible[#self.visible + 1] = item end
            end
            table.sort(self.visible, function(a, b)
                local x, y = self.tracks[M.pathKey(a.file)], self.tracks[M.pathKey(b.file)]
                if sort == 'title' and x.title ~= y.title then return x.title:lower() < y.title:lower() end
                if sort == 'artist' and x.artist ~= y.artist then return x.artist:lower() < y.artist:lower() end
                if x.album ~= y.album then return x.album:lower() < y.album:lower() end
                if x.disc ~= y.disc then return x.disc < y.disc end
                if x.track ~= y.track then return x.track < y.track end
                return a.file < b.file
            end)
        end
        return self.visible, #self.available, self.total
    end
    return view
end

function M.enqueue(queue, item, index, queued)
    local key = M.pathKey(item.file)
    if queued and queued[key] then return queued[key], false end
    if not queued then
        for i, entry in ipairs(queue) do if M.pathKey(entry.file) == key then return i, false end end
    end
    index = math.max(1, math.min(index or #queue + 1, #queue + 1))
    table.insert(queue, index, M.copy(item))
    if queued then
        if index < #queue then
            for path, i in pairs(queued) do if i >= index then queued[path] = i + 1 end end
        end
        queued[key] = index
    end
    return index, true
end

function M.indexOf(list, item)
    for i, value in ipairs(list) do if value == item then return i end end
end

function M.reorder(list, from, to, active)
    if list[from] and list[to] then table.insert(list, to, table.remove(list, from)) end
    return M.indexOf(list, active)
end

function M.shuffle(list, random)
    random = random or math.random
    for i = #list, 2, -1 do local j = random(i); list[i], list[j] = list[j], list[i] end
    return list
end

-- Handles handed back by an asynchronous open are adopted only by their generation.
function M.player(api, config)
    local p = {api = api, config = config, generation = 0, state = 'stopped', focused = true,
        elapsed = 0, duration = 0, durationRevision = 0, recent = {}, metadata = {}, durations = {}}
    function p:list(kind) return (kind or self.kind) == 'radio' and self.config.stations or self.config.music end
    function p:release()
        if self.handle then self.api.release(self.handle); self.handle = nil end
    end
    function p:stop()
        if self.handle and self.kind == 'music' then
            self:refresh()
        end
        self.generation = self.generation + 1
        if self.api.cancel then self.api.cancel() end
        self:release()
        self.state, self.resumeFocus, self.elapsed = 'stopped', false, 0
        self.duration, self.seekable = 0, false
        self.config.player.pause_play, self.config.player.stop = false, true
    end
    function p:canPlay()
        return self.focused or self.config.player.background_play == true
    end
    -- A step (wheel, hotkey) stops at 100% before going over it, so a boost is
    -- always a deliberate second step. Returns true when this change enters the
    -- boost range for the first time since volume was last at or below 100%.
    function p:volume(value, step)
        if value then
            if step and self.config.player.volume < 1 and value > 1 then value = 1 end
            self.config.player.volume = math.max(0, math.min(M.MAX_VOLUME, value))
        end
        local entered = false
        if self.config.player.volume <= 1 then self.boostWarned = false
        elseif not self.boostWarned then self.boostWarned, entered = true, value ~= nil end
        if self.handle then self.api.volume(self.handle, self.config.player.muted and 0 or self.config.player.volume) end
        return entered
    end
    function p:mute()
        self.config.player.muted = not self.config.player.muted
        self:volume()
    end
    function p:seek(seconds)
        if not self.handle or not self.seekable or not self.api.seek then return false end
        seconds = math.max(0, math.min(self.duration, seconds))
        if self.api.seek(self.handle, seconds) then
            self.elapsed = seconds
            if self.kind == 'music' and self.api.remember then
                self.api.remember(self.item.file, seconds, self.duration, true)
            end
            return true
        end
        return false
    end
    function p:previous(kind)
        if self.elapsed > 3 and self:seek(0) then return end
        self:step(-1, kind)
    end
    function p:changed(kind)
        if self.kind == kind then
            self.index = M.indexOf(self:list(kind), self.item)
            if self.index then self.config[kind == 'radio' and 'stationid' or 'musicid'] = self.index end
            self.order = nil
        end
        self.listRevision = (self.listRevision or 0) + 1
    end
    function p:refresh(skipRemember)
        if not self.handle then return end
        self.elapsed = self.api.position and self.api.position(self.handle) or 0
        self.duration = self.api.length and self.api.length(self.handle) or 0
        self.seekable = self.duration > 0 and self.api.seek ~= nil
            and (not self.api.seekable or self.api.seekable(self.handle))
        self.backend = self.api.backend and self.api.backend(self.handle) or 'MoonLoader'
        if self.kind == 'music' and self.duration > 0 then
            local key = M.pathKey(self.item.file)
            if self.durations[key] ~= self.duration then
                self.durations[key], self.durationRevision = self.duration, self.durationRevision + 1
            end
        end
        if not skipRemember and self.kind == 'music' and self.api.remember then
            self.api.remember(self.item.file, self.elapsed, self.duration)
        end
        local tags = self.api.tags and self.api.tags(self.handle) or {}
        local title = tags.title
        self.metadata = {title = title or (self.kind == 'radio' and self.item.name or M.basename(self.item.file)), artist = tags.artist or '', station = tags.station or ''}
        local display = title and ((tags.artist and tags.artist ~= '' and tags.artist .. ' - ' or '') .. title)
        if self.kind == 'radio' and title and title ~= '' and display ~= self.lastTitle then
            self.lastTitle = display
            table.insert(self.recent, 1, {title = display, time = (self.api.clock or os.time)()})
            if #self.recent > 20 then table.remove(self.recent) end
            if self.config.player.announce ~= false and self.api.announce then self.api.announce(display) end
        end
    end
    -- `paused` opens the source but leaves it paused (restoring a paused session).
    function p:play(kind, index, keepOrder, paused)
        self:stop()
        local list = self:list(kind)
        if #list == 0 then return end
        index = ((index - 1) % #list) + 1
        if not keepOrder or self.kind ~= kind then self.order = nil end
        self.kind, self.index, self.item = kind, index, list[index]
        self.config[kind == 'radio' and 'stationid' or 'musicid'] = index
        self.config.player.stop, self.config.player.pause_play = false, not paused
        self.config.player.last_kind = kind
        self.state, self.lastError, self.lastTitle = 'loading', nil, nil
        self.elapsed, self.duration, self.seekable = 0, 0, false
        self.metadata = {title = kind == 'radio' and self.item.name or M.basename(self.item.file), artist = '', station = ''}
        local generation = self.generation
        local function valid() return self.generation == generation end
        local source = self.item[kind == 'radio' and 'station' or 'file']
        local function fail(err)
            if not valid() then return end
            self.state, self.config.player.pause_play = 'failed', false
            self.lastError = 'Unable to play: ' .. source .. (err and (' (' .. tostring(err) .. ')') or '')
            self.api.report(self.lastError)
        end
        self.api.resolve(source, function(sources, err)
            if not valid() then return end
            if not sources or #sources == 0 then fail(err); return end
            local nextSource
            nextSource = function(i, previousError)
                if not valid() then return end
                if i > #sources then fail(previousError); return end
                local function loaded(handle, detail)
                    if not valid() then if handle and handle ~= 0 then self.api.release(handle) end; return end
                    if not handle or handle == 0 then nextSource(i + 1, detail); return end
                    self.handle = handle
                    local resumeAt = kind == 'music' and self.api.resume and self.api.resume(self.item.file)
                    self:volume()
                    local started, startError = self.api.action(handle, 'PLAY')
                    if started == false then self:release(); nextSource(i + 1, startError); return end
                    if not self:canPlay() or not self.config.player.pause_play then
                        self.api.action(handle, 'PAUSE')
                        self.state, self.resumeFocus = 'paused', not self:canPlay() and self.config.player.pause_play
                    else self.state = 'playing' end
                    self:refresh(resumeAt ~= nil)
                    if type(resumeAt) == 'number' and resumeAt > 0 and self.seekable then
                        if resumeAt < self.duration - 2 then
                            self:seek(resumeAt)
                        elseif self.api.remember then
                            self.api.remember(self.item.file, 0, self.duration, true)
                        end
                        self:refresh()
                    end
                end
                if self.api.open then self.api.open(sources[i], loaded, valid)
                else
                    local ok, handle, detail = pcall(self.api.load, sources[i])
                    if ok then loaded(handle, detail) else loaded(nil, tostring(handle)) end
                end
            end
            nextSource(1)
        end, valid)
    end
    -- Chooses the item after the current one under the repeat and shuffle rules,
    -- advancing the shuffle order; false when playback should end there.
    function p:nextIndex(delta, kind, automatic)
        local list = self:list(kind)
        if #list == 0 then return false end
        local index = self.config[kind == 'radio' and 'stationid' or 'musicid']
        local mode = self.config.player.repeat_mode or 'all'
        if automatic and mode == 'one' then return ((index - 1) % #list) + 1 end
        if self.config.player.shuffle then
            if not self.order or self.orderKind ~= kind then
                local bag = {}
                for _, item in ipairs(list) do if item ~= list[index] then bag[#bag + 1] = item end end
                self.order, self.orderKind = {bag = M.shuffle(bag), history = {list[index]}, cursor = 1}, kind
            end
            local order, chosen = self.order
            if delta < 0 then
                order.cursor = math.max(1, order.cursor - 1); chosen = order.history[order.cursor]
            elseif order.cursor < #order.history then
                order.cursor = order.cursor + 1; chosen = order.history[order.cursor]
            else
                if #order.bag == 0 then
                    if mode == 'off' then return false end
                    order.bag = {}
                    for i, item in ipairs(list) do order.bag[i] = item end
                    M.shuffle(order.bag)
                    if #order.bag > 1 and order.bag[#order.bag] == list[index] then
                        order.bag[1], order.bag[#order.bag] = order.bag[#order.bag], order.bag[1]
                    end
                end
                chosen = table.remove(order.bag)
                order.history[#order.history + 1], order.cursor = chosen, #order.history + 1
                if #order.history > 200 then table.remove(order.history, 1); order.cursor = order.cursor - 1 end
            end
            return M.indexOf(list, chosen) or 1
        end
        index = index + delta
        if mode == 'off' and index > #list then return false end
        if mode == 'off' and index < 1 then index = 1 end
        return ((index - 1) % #list) + 1
    end
    function p:step(delta, kind, automatic)
        kind = kind or self.kind or 'radio'
        if #self:list(kind) == 0 then self:stop(); return end
        local index = self:nextIndex(delta, kind, automatic)
        if not index then self:stop(); self.state = 'ended'; return end
        self:play(kind, index, true)
    end
    -- The music that would follow on its own, for the background advancer that
    -- keeps playing while the game loop is frozen (minimized). Simulated on a copy
    -- of the shuffle order, so the live order is untouched.
    function p:upcoming(count)
        if self.kind ~= 'music' or not self.item then return {} end
        local function copyOrder(order)
            if not order then return nil end
            local bag, history = {}, {}
            for i, item in ipairs(order.bag) do bag[i] = item end
            for i, item in ipairs(order.history) do history[i] = item end
            return {bag = bag, history = history, cursor = order.cursor}
        end
        local savedOrder, savedKind, savedIndex = self.order, self.orderKind, self.config.musicid
        self.order = copyOrder(savedOrder)
        local list, items = self.config.music, {}
        for _ = 1, count do
            local index = self:nextIndex(1, 'music', true)
            if not index then break end
            items[#items + 1] = list[index]
            self.config.musicid = index
        end
        self.order, self.orderKind, self.config.musicid = savedOrder, savedKind, savedIndex
        return items
    end
    -- Takes over a stream the background advancer started: it is the step-th
    -- upcoming item. Replays the live order that far so shuffle history stays
    -- consistent, then trusts the item that actually played.
    function p:adopt(handle, step, items)
        local item = items[step]
        local list = self.config.music
        for _ = 1, step do
            local index = self:nextIndex(1, 'music', true)
            if not index then break end
            self.config.musicid = index
        end
        self:release()
        self.generation = self.generation + 1
        self.kind, self.item, self.handle, self.state = 'music', item, handle, 'playing'
        self.index = M.indexOf(list, item) or self.config.musicid
        self.config.musicid = self.index
        self.config.player.pause_play, self.config.player.stop = true, false
        self.config.player.last_kind = 'music'
        self.lastError, self.lastTitle = nil, nil
        self:volume()
        self:refresh()
    end
    function p:toggle(kind)
        if self.state == 'loading' then self.config.player.pause_play = not self.config.player.pause_play
        elseif self.state == 'playing' then
            self.config.player.pause_play, self.resumeFocus = false, false
            self.api.action(self.handle, 'PAUSE'); self.state = 'paused'
        elseif self.state == 'paused' and self.handle then
            if not self:canPlay() then self.resumeFocus, self.config.player.pause_play = true, true; return end
            self.api.action(self.handle, 'RESUME'); self.state, self.config.player.pause_play = 'playing', true
        else
            kind = kind or self.kind or 'radio'
            self:play(kind, self.config[kind == 'radio' and 'stationid' or 'musicid'])
        end
    end
    function p:focus(focused)
        self.focused = focused
        if not self:canPlay() and self.state == 'playing' then
            self.api.action(self.handle, 'PAUSE'); self.state, self.resumeFocus = 'paused', true
        elseif self:canPlay() and self.resumeFocus and self.handle then
            self.api.action(self.handle, 'RESUME'); self.state, self.resumeFocus = 'playing', false
        end
    end
    function p:poll()
        if not self.handle then return end
        self:refresh()
        if self.state == 'playing' and self.api.status(self.handle) == 'STOPPED' then
            -- Ended counts as stopped, so a restart does not reopen the finished track.
            self:release(); self.state, self.config.player.pause_play, self.config.player.stop = 'ended', false, true
            local advance = self.config.player.advance ~= false
            if advance and self:canPlay() then self:step(1, nil, true) end
        end
    end
    return p
end
M._VERSION = '2.2.1'  -- versioned from radio 2.2.1, for the release manifest
return M
