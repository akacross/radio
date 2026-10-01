-- SPDX-License-Identifier: GPL-3.0-only
local imgui = require 'akacross.mimgui'
local scale = require 'akacross.scale'
local style = require 'akacross.style'
local window = require 'akacross.window'
local cursor = require 'akacross.cursor'
local config = require 'akacross.config'
local interface = require 'akacross.interface'
local fonts = require 'akacross.font_atlas'
local notifications = require 'akacross.notifications'
local keybinds = require 'akacross.keybinds'
local fa = require 'fAwesome6'
local ffi = require 'ffi'
local new = imgui.new
local M = {}
local BIND_ROWS = {
    {key = 'play_pause', label = 'Play / pause', trigger = 'KeyPressed'},
    {key = 'next', label = 'Next', trigger = 'KeyPressed'},
    {key = 'previous', label = 'Previous', trigger = 'KeyPressed'},
    {key = 'volume_up', label = 'Volume up', trigger = 'KeyPressed'},
    {key = 'volume_down', label = 'Volume down', trigger = 'KeyPressed'},
    {key = 'mute', label = 'Mute', trigger = 'KeyPressed'},
}

function M.new(app)
    local self = {}
    local w, h = getScreenResolution()
    local screen, mouse = imgui.ImVec2(w, h), imgui.ImVec2(0, 0)
    local prefs = {uiScale = new.float(1), position = imgui.ImVec2(w / 2, h / 2)}
    local cfg = config.open('radio')
    cfg:register('interface', prefs); cfg:load()
    local menu, hudOpen, moving = new.bool(false), new.bool(true), new.bool(false)
    local hudCursor, hudPos = new.bool(false), imgui.ImVec2(0, 0)
    local checkboxValue, volume, search = new.bool(false), new.float(1), new.char[256]()
    local albumSelection, musicSort = '', 'album'
    local artworkTexture, artworkPath, artworkIdentity, artworkKey, displayedArtwork = {}, nil, nil, nil, nil
    local artworkCache, artworkClock = {}, 0
    local retiredArtwork = {}
    local alive, initialized, scaleDirty = true, false, true
    local artworkLoader = require('akacross.textures').new{
        imgui = imgui, textures = artworkTexture, maxBytes = 5 * 1024 * 1024,
        asyncOnly = app.preview ~= true, syncOnly = app.preview == true,
        path = function(name) return name == artworkIdentity and artworkPath or nil end,
        ready = function() return initialized or app.preview == true end,
        debug = app.preview and function(message) print('[Radio preview] ' .. message) end or nil,
    }
    local seekGeneration
    local seekValue, draggingSeek, dragPayload = new.float(0), false, new.int(0)
    local edits, editing, binds = {}, {}, {}
    local clipper, windows, fontPath, largeFont, clearUntil
    local titleFill = imgui.ImVec4(0x1A / 255, 0x20 / 255, 0x29 / 255, 1)
    local hudFill = imgui.ImVec4(0.08, 0.10, 0.13, 0.90)
    local iconRange = new.ImWchar[3](fa.min_range, fa.max_range, 0)
    local settingsName, hudName = 'Radio Settings', 'Radio Controls'
    local function tooltip(text) if imgui.IsItemHovered() then imgui.SetTooltip('%s', text) end end
    local function text(value) imgui.TextUnformatted(app.text(value or '')) end
    local function icon(name, id, tip, size, active)
        if active then imgui.PushStyleColor(imgui.Col.Button, imgui.ImVec4(0.44, 0.26, 0.62, 1)) end
        local hit = imgui.Button(fa(name) .. '##' .. id, size or imgui.ImVec2(scale.f(30), scale.f(28)))
        tooltip(tip)
        if active then imgui.PopStyleColor() end
        return hit
    end
    local atlas = fonts.new{
        imgui = imgui, scale = scale, label = 'Radio', ready = function() return initialized end,
        build = function(atlasFonts)
            largeFont = nil
            local size = scale.font(14)
            if fontPath then atlasFonts:AddFontFromFileTTF(fontPath, size, nil, atlasFonts:GetGlyphRangesCyrillic())
            else atlasFonts:AddFontDefault() end
            local conf = imgui.ImFontConfig()
            conf.MergeMode, conf.PixelSnapH = true, true
            atlasFonts:AddFontFromMemoryCompressedBase85TTF(fa.get_font_data_base85('solid'), size, conf, iconRange)
            if fontPath then largeFont = atlasFonts:AddFontFromFileTTF(fontPath, scale.font(20), nil, atlasFonts:GetGlyphRangesCyrillic()) end
        end,
    }
    local toggleRowX, toggleRowWidth
    local function toggle(label, object, field, column)
        checkboxValue[0] = object[field]
        if column == 2 and toggleRowX then
            imgui.SameLine(toggleRowX + toggleRowWidth / 2)
        else
            toggleRowX, toggleRowWidth = imgui.GetCursorPosX(), imgui.GetContentRegionAvail().x
        end
        style.toggle(label, 'radio_' .. field, checkboxValue, 1)
        if checkboxValue[0] ~= object[field] then object[field] = checkboxValue[0]; return true end
        return false
    end
    local function edit(item, field, id, width)
        local buffers = edits[item]
        if not buffers then buffers = {}; edits[item] = buffers end
        if not buffers[field] then
            local value = app.text(item[field]); local capacity = math.max(4096, #value + 1)
            buffers[field] = {data = new.char[capacity](value), size = capacity}
        end
        local buffer = buffers[field]
        imgui.PushItemWidth(width)
        if imgui.InputText(id, buffer.data, buffer.size) then
            -- Existing paths/settings use the installation's ANSI codepage.
            item[field] = require('encoding').UTF8:decode(ffi.string(buffer.data))
        end
        imgui.PopItemWidth()
    end
    local function drawList(items, draw, rowHeight)
        local height = (rowHeight or math.max(scale.f(28), imgui.GetFrameHeight())) + imgui.GetStyle().ItemSpacing.y
        if not clipper then clipper = imgui.ImGuiListClipper(#items, height) else clipper:Begin(#items, height) end
        while clipper:Step() do for i = clipper.DisplayStart + 1, clipper.DisplayEnd do draw(i, items[i]) end end
    end
    local function volumeControl(id, width)
        local p = app.radio().player
        imgui.PushIDStr(id)
        local symbol = (p.muted or p.volume == 0) and 'VOLUME_XMARK' or (p.volume < 0.5 and 'VOLUME_LOW' or 'VOLUME_HIGH')
        if icon(symbol, 'mute', p.muted and 'Unmute' or 'Mute') then app.mute() end
        imgui.SameLine()
        volume[0] = p.volume * 100
        local padding = math.max(0, (scale.f(28) - imgui.GetTextLineHeight()) / 2)
        imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, imgui.ImVec2(scale.f(4), padding))
        imgui.PushItemWidth(math.max(1, math.min(width or scale.f(110), imgui.GetContentRegionAvail().x)))
        if imgui.SliderFloat('##volume', volume, 0, 100, '%.0f%%') then app.setVolume(volume[0] / 100) end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('%s', ('Volume: %d%% (wheel: 5%%)'):format(math.floor(p.volume * 100 + 0.5)))
            local wheel = imgui.GetIO().MouseWheel
            if wheel ~= 0 then app.setVolume(p.volume + wheel * 0.05) end
        end
        imgui.PopItemWidth(); imgui.PopStyleVar(); imgui.PopID()
    end
    local function seekControl()
        local p = app.player
        if seekGeneration ~= p.generation then draggingSeek, seekGeneration = false, p.generation end
        if not p.seekable then
            if p.kind == 'radio' then style.badge('LIVE', 'This stream has no finite seekable duration.') end
            return
        end
        if not draggingSeek then seekValue[0] = p.elapsed end
        local timeText = app.formatTime(draggingSeek and seekValue[0] or p.elapsed) .. ' / ' .. app.formatTime(p.duration)
        local width = math.max(scale.f(100), imgui.GetContentRegionAvail().x
            - imgui.CalcTextSize(timeText).x - imgui.GetStyle().ItemSpacing.x)
        imgui.PushItemWidth(width)
        imgui.SliderFloat('##seek', seekValue, 0, p.duration, '')
        local active = imgui.IsItemActive()
        if imgui.IsItemHovered() or active then imgui.SetTooltip('%s', app.formatTime(seekValue[0])) end
        if draggingSeek and not active then app.seek(seekValue[0]) end
        draggingSeek = active
        imgui.PopItemWidth(); imgui.SameLine()
        text(app.formatTime(draggingSeek and seekValue[0] or p.elapsed) .. ' / ' .. app.formatTime(p.duration))
    end
    local function transport(compact, inline)
        local options = app.radio().player
        if not compact then
            local spacing = imgui.GetStyle().ItemSpacing.x
            local width = scale.f(168) + spacing * 4
            if options.repeat_mode == 'one' then width = width + imgui.CalcTextSize('1').x + spacing end
            if not inline then
                local avail = imgui.GetContentRegionAvail().x
                imgui.SetCursorPosX(imgui.GetCursorPosX() + math.max(0, (avail - width) / 2))
            end
            if icon('SHUFFLE', 'shuffle', options.shuffle and 'Shuffle on' or 'Shuffle off', nil, options.shuffle) then app.setShuffle() end
            imgui.SameLine()
        end
        if icon('BACKWARD_STEP', 'previous', 'Previous; restart after 3 seconds') then app.previous() end
        imgui.SameLine()
        if icon(options.pause_play and 'PAUSE' or 'PLAY', 'play', options.pause_play and 'Pause' or 'Play',
            imgui.ImVec2(scale.f(compact and 38 or 48), scale.f(compact and 28 or 36)), true) then app.playPause() end
        imgui.SameLine()
        if icon('FORWARD_STEP', 'next', 'Next') then app.next() end
        if not compact then
            imgui.SameLine()
            if icon('REPEAT', 'repeat', 'Repeat: ' .. options.repeat_mode .. ' (click to cycle)', nil, options.repeat_mode ~= 'off') then app.cycleRepeat() end
            if options.repeat_mode == 'one' then imgui.SameLine(); text('1') end
        end
    end
    local stateColors = {playing = imgui.ImVec4(0.35, 0.82, 0.53, 1), failed = imgui.ImVec4(0.95, 0.35, 0.36, 1),
        loading = imgui.ImVec4(0.9, 0.7, 0.35, 1), paused = imgui.ImVec4(0.7, 0.6, 0.9, 1)}
    local function nowPlaying()
        local p = app.player
        local metadata = p.metadata or {}
        imgui.PushIDStr('now')
        local artSize = scale.f(112)
        if imgui.BeginChild('##artwork', imgui.ImVec2(artSize, artSize), true,
            imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse) then
            local texture = artworkIdentity and artworkTexture[artworkIdentity]
            local state = displayedArtwork
            if texture and state then
                local u0, v0, u1, v1 = 0, 0, 1, 1
                local width, height = tonumber(state.width) or 1, tonumber(state.height) or 1
                if width > height then u0, u1 = (1 - height / width) / 2, 1 - (1 - height / width) / 2
                elseif height > width then v0, v1 = (1 - width / height) / 2, 1 - (1 - width / height) / 2 end
                local available = imgui.GetContentRegionAvail()
                local side = math.max(1, math.min(available.x, available.y))
                imgui.Image(texture, imgui.ImVec2(side, side),
                    imgui.ImVec2(u0, v0), imgui.ImVec2(u1, v1))
            else
                local glyph = fa(p.kind == 'radio' and 'RADIO' or 'MUSIC')
                text(glyph)
                if state and state.error then tooltip(state.error) end
            end
        end
        imgui.EndChild(); imgui.SameLine()
        if imgui.BeginChild('##nowInfo', imgui.ImVec2(0, scale.f(145)), false,
            imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse) then
        text(fa(p.kind == 'radio' and 'RADIO' or 'MUSIC'))
        imgui.SameLine()
        local title = metadata.title or 'Choose your music'
        local state = p.state:sub(1, 1):upper() .. p.state:sub(2)
        if p.state == 'loading' then state = state .. string.rep('.', math.floor(imgui.GetTime() * 4) % 4) end
        local headerRight = imgui.GetCursorPosX() + imgui.GetContentRegionAvail().x
        local stateWidth = imgui.CalcTextSize(state).x + imgui.GetStyle().FramePadding.x * 2
        if largeFont then imgui.PushFont(largeFont) end
        local titleWidth = math.max(scale.f(100), headerRight - imgui.GetCursorPosX()
            - stateWidth - imgui.GetStyle().ItemSpacing.x)
        if imgui.BeginChild('##currentTitle', imgui.ImVec2(titleWidth, imgui.GetTextLineHeight()), false,
            imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse + imgui.WindowFlags.NoInputs) then
            text(title)
        end
        imgui.EndChild(); tooltip(app.text(title))
        if largeFont then imgui.PopFont() end
        imgui.SameLine()
        imgui.SetCursorPosX(headerRight - stateWidth)
        local color = stateColors[p.state] or imgui.ImVec4(0.65, 0.68, 0.73, 1)
        imgui.PushStyleColor(imgui.Col.Text, color)
        local fill = imgui.ImVec4(color.x, color.y, color.z, 0.15)
        imgui.PushStyleColor(imgui.Col.Button, fill)
        imgui.PushStyleColor(imgui.Col.ButtonHovered, fill)
        imgui.PushStyleColor(imgui.Col.ButtonActive, fill)
        imgui.PushStyleVarFloat(imgui.StyleVar.FrameRounding, scale.f(8))
        imgui.SmallButton(state .. '##state')
        tooltip(p.lastError or ('Backend: ' .. (p.backend or 'not opened')))
        imgui.PopStyleVar(); imgui.PopStyleColor(4)
        local station = p.kind == 'radio' and p.item and ((p.item.name == 'New station' and metadata.station and metadata.station ~= '') and metadata.station or app.text(p.item.name)) or ''
        imgui.TextDisabled('%s', metadata.artist and metadata.artist ~= '' and metadata.artist or station)
        seekControl()
        local itemSpacing = imgui.GetStyle().ItemSpacing
        imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing,
            imgui.ImVec2(itemSpacing.x, 0))
        imgui.NewLine()
        imgui.SetCursorPosY(imgui.GetCursorPosY() - scale.f(16))
        local rowStart = imgui.GetCursorPosX()
        local rowWidth = imgui.GetContentRegionAvail().x
        local spacing = imgui.GetStyle().ItemSpacing.x
        local controlCount = p.seekable and 3 or 1
        local controlWidth = scale.f(30) * controlCount
        local volumeIconWidth = scale.f(30)
        local repeatLabelWidth = app.radio().player.repeat_mode == 'one' and imgui.CalcTextSize('1').x or 0
        local spacingCount = 4 + (repeatLabelWidth > 0 and 1 or 0) + controlCount
        local sliderWidth = math.max(1, math.min(scale.f(160),
            rowWidth - scale.f(168) - repeatLabelWidth - controlWidth - volumeIconWidth - spacing * spacingCount))
        local volumeWidth = volumeIconWidth + spacing + sliderWidth
        local volumeX = rowStart + rowWidth - volumeWidth
        transport(false, true)
        imgui.SameLine()
        if icon('STOP', 'stop', 'Stop and release audio') then app.stop() end
        if p.seekable then
            imgui.SameLine()
            if icon('ROTATE_LEFT', 'back10', 'Back 10 seconds') then app.skip(-10) end
            imgui.SameLine()
            if icon('ROTATE_RIGHT', 'forward10', 'Forward 10 seconds') then app.skip(10) end
        end
        imgui.SameLine(volumeX)
        volumeControl('mainVolume', sliderWidth)
        imgui.PopStyleVar()
        imgui.SetCursorPosY(imgui.GetCursorPosY() + scale.f(7))
        imgui.Separator()
        end
        imgui.EndChild()
        imgui.PopID()
    end
    local function consumeArtwork(state)
        if not state or not state.owned or not app.artworkConsumed then return end
        if state.identity and artworkLoader:isBusy(state.identity) then retiredArtwork[#retiredArtwork + 1] = state
        else app.artworkConsumed(state) end
    end
    local function touchArtwork(identity, state)
        if not identity then return end
        artworkClock = artworkClock + 1
        local cached = artworkCache[identity]
        if not cached then
            cached = {bytes = math.min(tonumber(state.width) or 0, 4096)
                * math.min(tonumber(state.height) or 0, 4096) * 4}
            artworkCache[identity] = cached
        end
        cached.used = artworkClock
        while true do
            local count, total, oldest, oldestUsed = 0, 0, nil, math.huge
            for key, item in pairs(artworkCache) do
                count, total = count + 1, total + item.bytes
                if key ~= artworkIdentity and item.used < oldestUsed then oldest, oldestUsed = key, item.used end
            end
            if (count <= 6 and total <= 32 * 1024 * 1024) or not oldest then break end
            artworkLoader:release(oldest)
            artworkCache[oldest] = nil
        end
    end
    local function dragHandle(kind, i)
        icon('GRIP_VERTICAL', 'drag', 'Drag to reorder')
        if imgui.BeginDragDropSource() then
            dragPayload[0] = i
            imgui.SetDragDropPayload('RADIO_' .. kind, dragPayload, ffi.sizeof(dragPayload))
            text('Move row ' .. i)
            imgui.EndDragDropSource()
        end
    end
    local function dropTarget(kind, i)
        if imgui.BeginDragDropTarget() then
            local payload = imgui.AcceptDragDropPayload('RADIO_' .. kind)
            local from
            if payload ~= nil and payload ~= ffi.NULL and payload.DataSize == ffi.sizeof(dragPayload) then
                from = tonumber(ffi.cast('int *', payload.Data)[0])
            end
            imgui.EndDragDropTarget()
            if from then return {kind, from, i} end
        end
    end
    local function row(label, selected)
        imgui.Selectable(app.text(label):gsub('##', '# #') .. '##row', selected, 0, imgui.ImVec2(0, math.max(scale.f(28), imgui.GetFrameHeight())))
        return imgui.IsItemHovered() and imgui.IsMouseDoubleClicked(0)
    end
    local function drawStations()
        app.radio().player.music_player = 1
        style.section('Stations')
        if icon('PLUS', 'addStation', 'Add station') then
            local list = app.radio().stations; list[#list + 1] = {station = '', name = 'New station'}; editing[list[#list]] = true
        end
        local deleted, moved
        for i, item in ipairs(app.radio().stations) do
            imgui.PushIDInt(i)
            dragHandle('radio', i); imgui.SameLine()
            if icon('PLAY', 'stationPlay', 'Play station') then app.play('radio', i) end
            imgui.SameLine(); if icon('PEN_TO_SQUARE', 'editStation', 'Edit name and URL') then editing[item] = not editing[item] end
            imgui.SameLine(); if icon('TRASH', 'deleteStation', 'Delete station') then deleted = i end
            imgui.SameLine()
            local active = app.player.kind == 'radio' and app.player.item == item
            local label = item.name
            if active and app.player.lastTitle then label = label .. '  -  ' .. app.player.metadata.title end
            if row(label, active) then app.play('radio', i) end
            moved = dropTarget('radio', i) or moved
            if editing[item] then
                local width = math.max(scale.f(100), imgui.GetContentRegionAvail().x - scale.f(60))
                edit(item, 'name', 'Name', width); edit(item, 'station', 'URL', width)
                edit(item, 'artwork', 'Artwork path or HTTP(S) URL', width)
            end
            imgui.PopID()
        end
        if deleted then local item = app.radio().stations[deleted]; edits[item], editing[item] = nil, nil; app.remove('radio', deleted)
        elseif moved then app.reorder(unpack(moved)) end
    end
    local function musicRow(item, selected, prefix)
        local track = app.track(item)
        local detail = track.artist .. '  |  ' .. track.album
        local duration = app.duration(item)
        detail = detail .. '  |  ' .. track.format .. (duration and '  ' .. app.formatTime(duration) or '')
        local label = (prefix or '') .. track.title .. '\n' .. detail
        imgui.Selectable(app.text(label):gsub('##', '# #') .. '##track', selected, 0, imgui.ImVec2(0, scale.f(48)))
        local double = imgui.IsItemHovered() and imgui.IsMouseDoubleClicked(0)
        tooltip(app.text(track.title .. '\n' .. track.artist .. '\n' .. track.album .. '\n' .. item.file))
        return double
    end
    local function drawLibrary()
        app.radio().player.music_player = 2
        style.section('Your music')
        local query = ffi.string(search)
        local padding = math.max(0, (scale.f(28) - imgui.GetTextLineHeight()) / 2)
        imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, imgui.ImVec2(scale.f(4), padding))
        imgui.AlignTextToFramePadding(); text(fa('MAGNIFYING_GLASS')); imgui.SameLine()
        imgui.PushItemWidth(math.max(scale.f(140), imgui.GetContentRegionAvail().x
            - scale.f(30) - imgui.GetStyle().ItemSpacing.x))
        imgui.InputText('##search', search, ffi.sizeof(search)); imgui.PopItemWidth(); imgui.PopStyleVar()
        tooltip('Search titles, artists, albums or filenames')
        query = ffi.string(search)
        imgui.SameLine()
        if icon('ARROWS_ROTATE', 'sync', 'Rescan folders and read music tags') then app.scan(false) end
        local completed, indexed, busy, err = app.indexing()
        if busy then imgui.TextDisabled('%s', ('Reading music tags: %d / %d'):format(completed, indexed))
        elseif err then imgui.TextDisabled('Tags unavailable'); tooltip(err) end
        local albums = app.albums()
        local selected
        for _, album in ipairs(albums) do if album.key == albumSelection then selected = album end end
        if albumSelection ~= '' and not selected then albumSelection = '' end
        if imgui.BeginChild('##albums', imgui.ImVec2(scale.f(180), 0), true) then
            style.section('Albums')
            if imgui.Selectable('All music', albumSelection == '') then albumSelection = '' end
            for i, album in ipairs(albums) do
                imgui.PushIDInt(i)
                local caption = album.name .. '\n' .. album.artist .. '  (' .. album.count .. ')'
                if imgui.Selectable(app.text(caption):gsub('##', '# #') .. '##album', albumSelection == album.key, 0,
                    imgui.ImVec2(0, scale.f(48))) then albumSelection = album.key end
                tooltip(app.text(album.name .. '\n' .. album.artist))
                imgui.PopID()
            end
        end
        imgui.EndChild(); imgui.SameLine()
        if imgui.BeginChild('##tracks', imgui.ImVec2(0, 0), false) then
            local items, available, total = app.library(query, albumSelection, musicSort)
            if imgui.Button(fa('PLAY') .. ' Play selection') then app.playAll(query, albumSelection, musicSort) end
            tooltip('Queue and play these matching tracks in order')
            imgui.SameLine()
            if imgui.Button(fa('PLUS') .. ' Add all') then app.addAll(query, albumSelection, musicSort) end
            tooltip('Add all matching tracks to the end of the queue')
            imgui.PushItemWidth(scale.f(130))
            if imgui.BeginCombo('Sort', musicSort:sub(1, 1):upper() .. musicSort:sub(2)) then
                for _, sort in ipairs({'album', 'artist', 'title'}) do
                    if imgui.Selectable(sort, sort == musicSort) then musicSort = sort end
                end
                imgui.EndCombo()
            end
            imgui.PopItemWidth()
            imgui.TextDisabled('%s', ('%d matching  |  %d available / %d tracks'):format(#items, available, total))
            if #items == 0 then imgui.TextDisabled('No available tracks. Rescan folders or remove tracks from the queue.') end
            drawList(items, function(i, item)
                imgui.PushIDInt(i)
                if icon('PLAY', 'libraryPlay', 'Play now') then app.enqueue(item, true, true) end
                imgui.SameLine(); if icon('PLUS', 'add', 'Add to queue') then app.enqueue(item) end
                imgui.SameLine(); if icon('ARROW_TURN_DOWN', 'playNext', 'Play next') then app.enqueue(item, true) end
                imgui.SameLine()
                if musicRow(item, false) then app.enqueue(item, true, true) end
                imgui.PopID()
            end, scale.f(48))
        end
        imgui.EndChild()
    end
    local function drawQueue()
        app.radio().player.music_player = 3
        style.section('Up next')
        toggle('Automatically play next', app.radio().player, 'advance', 1)
        local count, duration, known = app.queueSummary()
        if icon('TRASH', 'clearQueue', clearUntil and imgui.GetTime() < clearUntil and 'Click again to clear the queue' or 'Clear queue') then
            if clearUntil and imgui.GetTime() < clearUntil then app.clearQueue(); clearUntil = nil else clearUntil = imgui.GetTime() + 3 end
        end
        imgui.SameLine(); if icon('SHUFFLE', 'shuffleQueue', 'Reorder the queue randomly') then app.shuffleQueue() end
        imgui.SameLine(); imgui.TextDisabled('%s', ('%d tracks / %s%s'):format(count, app.formatTime(duration), known < count and ' known' or ''))
        if clearUntil and imgui.GetTime() < clearUntil then imgui.TextDisabled('Click the trash again within 3 seconds to clear.') end
        local deleted, moved
        drawList(app.radio().music, function(i, item)
            imgui.PushIDInt(i)
            dragHandle('music', i); imgui.SameLine()
            if icon('TRASH', 'remove', 'Remove from queue') then deleted = i end
            imgui.SameLine()
            local active = app.player.kind == 'music' and app.player.item == item
            local prefix = (active and fa(app.player.state == 'playing' and 'PLAY' or 'MUSIC') .. ' ' or '') .. i .. '. '
            if musicRow(item, active, prefix) then app.play('music', i) end
            moved = dropTarget('music', i) or moved
            imgui.PopID()
        end, scale.f(48))
        if deleted then app.remove('music', deleted) elseif moved then app.reorder(unpack(moved)) end
    end
    local function drawFolders()
        app.radio().player.music_player = 4
        style.section('Music folders')
        if icon('FOLDER', 'addFolder', 'Add folder') then
            local list = app.radio().folders; list[#list + 1] = {folder = '', name = 'New folder'}
        end
        imgui.SameLine(); if imgui.Button(app.scanning() and 'Scanning...' or 'Sync') then app.scan(false) end
        imgui.SameLine(); if imgui.Button('Merge') then app.scan(true) end
        imgui.SameLine(); if imgui.Button('Clear library') then app.clearLibrary() end
        for i, folder in ipairs(app.radio().folders) do
            imgui.PushIDInt(i)
            local available = imgui.GetContentRegionAvail().x
            edit(folder, 'name', '##name', available * 0.25); imgui.SameLine()
            edit(folder, 'folder', '##path', math.max(scale.f(80), available * 0.75 - scale.f(60)))
            imgui.SameLine(); local deleted = icon('TRASH', 'deleteFolder', 'Remove folder'); imgui.PopID()
            if deleted then edits[folder] = nil; table.remove(app.radio().folders, i); break end
        end
    end
    local outputDevices
    local function drawSettings()
        local radio = app.radio()
        style.section('Playback')
        imgui.TextDisabled('Backend: %s', app.player.backend or 'BASS (opens on playback)')
        outputDevices = outputDevices or (app.outputs and app.outputs() or {})
        local outputName = radio.player.output_device ~= '' and radio.player.output_device or 'Automatic'
        for _, device in ipairs(outputDevices) do
            if device.key == radio.player.output_device then outputName = device.name end
        end
        style.labelled('Audio output')
        imgui.PushItemWidth(math.max(scale.f(100), imgui.GetContentRegionAvail().x - scale.f(80)))
        if imgui.BeginCombo('##audioOutput', app.text(outputName or 'Automatic')) then
            if imgui.Selectable('Automatic', radio.player.output_device == '') then app.selectOutput('') end
            for _, device in ipairs(outputDevices) do
                local label = app.text(device.name) .. (device.available and '' or ' (unavailable)')
                if imgui.Selectable(label .. '##output' .. device.id, radio.player.output_device == device.key)
                    and device.available then app.selectOutput(device.key) end
                if not device.available then tooltip('This device is disabled or not initialized by the game/MoonLoader.') end
            end
            imgui.EndCombo()
        end
        imgui.PopItemWidth(); style.endLabelled()
        imgui.SameLine(); if imgui.Button('Refresh##outputs') then outputDevices = app.outputs() end

        toggle('Play on startup', radio.player, 'autoplay', 1)
        toggle('Automatically play next', radio.player, 'advance', 2)
        toggle('Show controls', radio, 'toggle', 1)
        if toggle('Background play', radio.player, 'background_play', 2) then app.backgroundPlay() end
        tooltip('Keep playing and advance tracks while the game is unfocused.')
        toggle('Announce tracks', radio.player, 'announce', 1)
        if toggle('NoRadio', radio, 'noradio', 2) then app.toggleGameRadio(radio.noradio) end
        style.labelled('Volume'); volumeControl('settingsVolume', imgui.GetContentRegionAvail().x); style.endLabelled()
        style.section('Preferences')
        if toggle('Autosave', radio, 'autosave', 1) then app.save() end
        toggle('Auto-update', radio, 'autoupdate', 2)
        if imgui.Button(app.updating() and 'Checking...' or 'Check for updates') then app.update() end
        keybinds.render(binds, BIND_ROWS)
        local saved = {}
        for name, bind in pairs(binds) do saved[name] = {Keys = bind.Keys, Types = bind.Types, enabled = bind.Toggle[0]} end
        app.setHotkeys(saved)
    end
    local function drawHistory()
        style.section('Recently played')
        if #app.player.recent == 0 then imgui.TextDisabled('Radio song titles will appear here as stations send metadata.') end
        for i, entry in ipairs(app.player.recent) do
            imgui.PushIDInt(i)
            if icon('COPY', 'copy', 'Copy track title') then imgui.SetClipboardText(entry.title) end
            imgui.SameLine(); text(os.date('%H:%M:%S', entry.time) .. '  ' .. entry.title); imgui.PopID()
        end
    end
    local interfaceOptions = {
        uiScale = prefs.uiScale, onApply = function() scaleDirty = true end,
        factors = {{label = 'Radio', value = scale.get}}, notes = {'Scales the music player and its settings.'},
        extras = function()
            style.section('Player position')
            if imgui.Button(moving[0] and 'Done moving' or 'Move controls') then
                moving[0] = not moving[0]; if moving[0] then app.radio().toggle = true end
            end
            imgui.TextDisabled('Drag by the grip bar. Escape finishes moving.')
        end,
    }
    local tabs = {
        {id = 'now', label = 'Now Playing', draw = drawHistory},
        {id = 'stations', label = 'Stations', draw = drawStations},
        {id = 'library', label = 'Library', draw = drawLibrary},
        {id = 'queue', label = 'Queue', draw = drawQueue},
        {id = 'folders', label = 'Folders', draw = drawFolders},
        {id = 'settings', label = 'Settings', draw = drawSettings},
        {id = 'interface', label = 'Interface', draw = function() interfaceOptions.uiScale = prefs.uiScale; interface.render(interfaceOptions) end},
    }
    local function resync()
        local factor = tonumber(prefs.uiScale[0])
        prefs.uiScale[0] = factor == factor and math.max(0.5, math.min(2, factor)) or 1
        interface.resync(prefs.uiScale)
        edits, editing, binds, draggingSeek = {}, {}, {}, false
        for i, tab in ipairs(tabs) do tab.flags = i == app.radio().player.music_player + 1 and 2 or 0 end
        keybinds.cancel()
        for name, bind in pairs(app.radio().hotkeys) do binds[name] = {Toggle = new.bool(bind.enabled), Keys = bind.Keys, Types = bind.Types} end
        hudPos.x, hudPos.y = app.radio().imgui.pos[1], app.radio().imgui.pos[2]
        if windows then windows:get(settingsName).pos = prefs.position; windows:buildSizes() end
        scaleDirty = true
    end
    function self:resync() resync() end
    function self:reload() cfg:load(); resync() end
    function self:reset() cfg:reset(); resync() end
    function self:save() cfg:save() end
    function self:toggle() menu[0] = not menu[0] end
    function self:message(message, kind) notifications.Notification('Radio', app.text(message), kind or 'info', 5) end
    function self:shutdown()
        alive, menu[0], moving[0], hudCursor[0] = false, false, false, false
        for identity in pairs(artworkTexture) do artworkLoader:release(identity) end
        consumeArtwork(displayedArtwork)
        displayedArtwork, artworkPath = nil, nil
        keybinds.cancel(); cursor.shutdown()
    end
    -- Window messages arrive outside Radio's frame, while the process-wide ImGui
    -- context may belong to another script or be NULL after one reloads. Read the
    -- focus tick published from the render path instead of GetIO().
    function self:inputBlocked()
        return not initialized or keybinds.isCapturing()
            or (window.textInputActive ~= nil and window.textInputActive())
    end
    function self:onWindowMessage(message, key, extra)
        if not sampIsChatInputActive() and not sampIsDialogActive() and not isPauseMenuActive()
            and keybinds.captureMessage(message, key) then consumeWindowMessage(true, false); return true end
        return window.escapeKey(message, key, extra)
    end
    windows = window.new{
        screenRes = screen, mousePos = mouse,
        onTitleBar = function(name, title)
            local spec = windows:get(name)
            style.titleBar{title = title, color = titleFill, scaledHeight = spec.titlebarHeight[0], onClose = function() spec.open[0] = false end}
        end,
    }
    local card = {title = function() return 'Radio' end, right = function() return 'v' .. app.version end,
        status = function() return #app.radio().stations .. ' stations  /  ' .. #app.radio().music .. ' queued' end}
    windows:add(settingsName, {
        open = menu, pos = prefs.position, pivot = imgui.ImVec2(0.5, 0.5), size = imgui.ImVec2(0, 0),
        flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
        borderSize = new.float(1), dragging = new.bool(true), titlebarHeight = new.int(30),
        overlay = new.bool(false), role = window.ROLE_WINDOW, allowCursor = new.bool(true),
        conditions = function() return app.ready() and not isPauseMenuActive() end,
        sizer = function(size) size.x, size.y = scale.i(780), scale.i(720); scale.clampToScreen(size, 0.92) end,
        draw = function()
            style.card(card); nowPlaying()
            imgui.SetCursorPosY(imgui.GetCursorPosY() - scale.f(8))
            style.tabBodies('##radioTabs', '##radioBody_', tabs, style.tabBodySize)
            for _, tab in ipairs(tabs) do tab.flags = 0 end
            imgui.Separator()
            if imgui.Button('Save') and app.save() then self:message('Settings saved.', 'success') end
            imgui.SameLine(); if imgui.Button('Reload settings') then app.reload() end
            imgui.SameLine(); if imgui.Button('Reset to defaults') then app.reset() end
            imgui.SameLine(); if imgui.Button('Close') then menu[0] = false end
        end,
    })
    windows:add(hudName, {
        open = hudOpen, pos = hudPos, pivot = imgui.ImVec2(0, 0), size = imgui.ImVec2(0, 0),
        flags = window.OVERLAY_FLAGS + imgui.WindowFlags.AlwaysAutoResize,
        role = window.ROLE_WINDOW, layer = window.LAYER_OVERLAY, overlay = new.bool(true),
        allowCursor = hudCursor, dragging = moving, titlebarHeight = new.int(30),
        escape = function() return moving[0] end, onEscape = function() moving[0] = false; return true end,
        conditions = function()
            return app.ready() and app.radio().toggle and not isPauseMenuActive()
                and not sampIsScoreboardOpen() and sampGetChatDisplayMode() > 0 and not isKeyDown(VK_F10)
        end,
        style = function(p)
            p:color(imgui.Col.WindowBg, hudFill)
            p:varFloat(imgui.StyleVar.WindowRounding, scale.f(10))
            p:varVec2(imgui.StyleVar.WindowPadding, imgui.ImVec2(scale.f(12), scale.f(9)))
        end,
        draw = function()
            if moving[0] then text(fa('GRIP_VERTICAL') .. ' Move') end
            local p = app.player
            local interactive = menu[0] or moving[0] or sampIsChatInputActive()
            text(fa(p.kind == 'radio' and 'RADIO' or 'MUSIC')); imgui.SameLine()
            local title = app.text((p.metadata or {}).title or 'Radio')
            local width = scale.f(220)
            if imgui.BeginChild('##marquee', imgui.ImVec2(width, imgui.GetTextLineHeight()), false,
                imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse + imgui.WindowFlags.NoInputs) then
                local overflow = math.max(0, imgui.CalcTextSize(title).x - width)
                local x = imgui.GetCursorPosX()
                if overflow > 0 then imgui.SetCursorPosX(x - ((imgui.GetTime() * scale.f(24)) % (overflow + width * 0.5))) end
                text(title)
            end
            imgui.EndChild()
            if p.seekable then imgui.ProgressBar(p.duration > 0 and p.elapsed / p.duration or 0, imgui.ImVec2(width + scale.f(25), scale.f(3)), '')
            elseif p.kind == 'radio' then style.badge('LIVE') end
            if interactive then
                transport(true)
                if imgui.IsWindowHovered(imgui.HoveredFlags.RootAndChildWindows) then volumeControl('hudVolume', scale.f(155)) end
            else
                text(fa('BACKWARD_STEP') .. '    ' .. fa(app.radio().player.pause_play and 'PAUSE' or 'PLAY') .. '    ' .. fa('FORWARD_STEP'))
            end
        end,
    })
    resync()
    scale.onRebuild(function() windows:buildSizes() end)
    imgui.OnInitialize(function()
        initialized = true; imgui.GetIO().IniFilename = nil
        scale.recompute(prefs.uiScale[0]); scale.setDpi(imgui.GetDpiScale())
        fontPath = fonts.firstExisting({getFolderPath(0x14) .. '/trebucbd.ttf', getWorkingDirectory() .. '/resource/fonts/SamsungSans-Regular.ttf'})
        atlas:seed(); atlas:rebuild(); style.apply(); scaleDirty = false; windows:buildSizes()
    end)
    local frame = imgui.OnFrame(function() return alive and app.ready() end,
    function()
        local sw, sh = getScreenResolution()
        if sw ~= screen.x or sh ~= screen.y then screen.x, screen.y, scaleDirty = sw, sh, true end
        if scaleDirty then
            scaleDirty = false; scale.recompute(prefs.uiScale[0]); atlas:rebuild(); style.apply(); windows:buildSizes()
        end
        local artwork = app.artwork and app.artwork() or nil
        local key = artwork and (tostring(artwork.key) .. '|' .. tostring(artwork.status) .. '|' .. tostring(artwork.path or '')) or nil
        if key ~= artworkKey then
            local nextIdentity = artwork and artwork.status == 'ready' and artwork.identity or nil
            if artworkIdentity and artworkIdentity ~= nextIdentity then artworkLoader:cancel(artworkIdentity) end
            consumeArtwork(displayedArtwork)
            artworkKey, displayedArtwork = key, artwork
            artworkPath = artwork and artwork.status == 'ready' and artwork.path or nil
            artworkIdentity = nextIdentity
            if artworkIdentity then
                artworkLoader:want(artworkIdentity, -100)
                touchArtwork(artworkIdentity, artwork)
            end
        end
        artworkLoader:pump()
        if artworkIdentity and artworkTexture[artworkIdentity] then touchArtwork(artworkIdentity, displayedArtwork) end
        if artworkIdentity and artworkTexture[artworkIdentity] and displayedArtwork and app.artworkConsumed then
            app.artworkConsumed(displayedArtwork)
        end
        if artworkIdentity and artworkLoader.failed[artworkIdentity] and displayedArtwork and displayedArtwork.owned and app.artworkConsumed then
            app.artworkConsumed(displayedArtwork)
        end
        for i = #retiredArtwork, 1, -1 do
            local state = retiredArtwork[i]
            if not artworkLoader:isBusy(state.identity) then app.artworkConsumed(table.remove(retiredArtwork, i)) end
        end
        local hud = windows:get(hudName)
        local interactive = menu[0] or moving[0] or sampIsChatInputActive()
        hud.flags = window.OVERLAY_FLAGS + imgui.WindowFlags.AlwaysAutoResize + (interactive and 0 or imgui.WindowFlags.NoMouseInputs)
        hudCursor[0] = moving[0]
    end,
    function()
        mouse.x, mouse.y = getCursorPos()
        notifications.RenderNotifications(); windows:render(); notifications.RenderModalNotifications()
        app.radio().imgui.pos[1], app.radio().imgui.pos[2] = hudPos.x, hudPos.y
    end)
    cursor.setup{guards = {spawned = false}}
    cursor.attach(frame); windows:attachCursor(cursor, 'Radio'); windows:attachLayers('Radio'); notifications.AttachCursor(cursor, 'Radio')
    return self
end
return M
