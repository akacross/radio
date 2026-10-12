-- SPDX-License-Identifier: GPL-3.0-only
local imgui = require 'akacross.mimgui'
local scale = require 'akacross.scale'
local style = require 'akacross.style'
local window = require 'akacross.window'
local cursor = require 'akacross.cursor'
local config = require 'akacross.config'
local interface = require 'akacross.interface'
local fonts = require 'akacross.font_atlas'
local appM = require 'akacross.app'
local updateUiM = require 'akacross.update_ui'
local notifications = require 'akacross.notifications'
local fa = require 'fAwesome6'
local ffi = require 'ffi'
local new = imgui.new
local M = {}

function M.new(app)
    local self = {}
    local w, h = getScreenResolution()
    local screen, mouse = imgui.ImVec2(w, h), imgui.ImVec2(0, 0)
    -- The accent defaults to the shared family purple and, like autobind's, is the
    -- user's choice; akacross.config saves it with the other interface settings.
    local defaultAccent = style.ACCENT or {0.62, 0.36, 0.86}
    -- hudScale: the player overlay's own size (on the resolution, not the UI
    -- scale); hudControls: 'below' or 'above' the now-playing lines;
    -- matchRefresh: the player, and the menu while it sits open, redraw at the
    -- monitor's refresh rate instead of 30 Hz (off by default)
    local prefs = {uiScale = new.float(1), position = imgui.ImVec2(w / 2, h / 2),
        accent = imgui.ImVec4(defaultAccent[1], defaultAccent[2], defaultAccent[3], 1),
        hudScale = new.float(1), hudControls = 'below', matchRefresh = new.bool(false)}
    -- The scrolling title and the progress bar move every frame, so at a fixed
    -- 30 Hz on a 144 Hz screen they step; Match refresh rate follows the
    -- monitor (akacross.window displayHz) instead. Read by name each call: a
    -- config load replaces the cdata.
    local MOVING_HZ = 30
    local function movingHz()
        return prefs.matchRefresh and prefs.matchRefresh[0] and window.displayHz() or MOVING_HZ
    end
    -- Radio's config set (config/radio/), shared with its settings and resume
    -- entries; its polling also autosaves these preferences.
    local cfg = type(app.config) == 'table' and app.config or config.open('radio')
    cfg:register('interface', prefs, {schema = {version = 1, ranges = {hudScale = {0.5, 2.5}}}}); cfg:load('interface')
    local menu, hudOpen = new.bool(false), new.bool(true)
    local hudPos, hudPivot = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
    local checkboxValue, volume, search = new.bool(false), new.float(1), new.char[256]()
    local albumSelection, musicSort = '', 'album'
    local artworkTexture, artworkPath, artworkIdentity, artworkKey, displayedArtwork = {}, nil, nil, nil, nil
    local artworkCache, artworkClock = {}, 0
    local retiredArtwork = {}
    -- `terminating`: the exit gate (shutdown sets it); `uiApp`: akacross.app, made below
    local terminating, initialized, uiApp = false, false, nil
    local artworkLoader = require('akacross.textures').new{
        imgui = imgui, textures = artworkTexture, maxBytes = 5 * 1024 * 1024,
        -- decoded in the read lane, no bigger than the cover is drawn (148 px
        -- scaled): D3DX took 157 ms of a frame for a 344 KB JPEG
        decode = {maxSize = function() return scale.f(148) > 256 and 512 or 256 end},
        asyncOnly = app.preview ~= true, syncOnly = app.preview == true,
        path = function(name) return name == artworkIdentity and artworkPath or nil end,
        ready = function() return initialized or app.preview == true end,
        debug = app.preview and function(message) print('[Radio preview] ' .. message) end or nil,  -- print: the host preview's console
    }
    local seekGeneration, accentBuffer = nil, new.float[3]()
    local hudVolumeUntil = 0
    local seekValue, draggingSeek, dragPayload = new.float(0), false, new.int(0)
    local edits, editing = {}, {}
    -- the entry's bind set (akacross.hotkeys): the hotkeys and the Menu key
    local bindSet = app.bindSet
    -- the entry's release (akacross.updater): banner, Interface section, window
    local release = app.release
    local clipper, windows, largeFont, smallFont, artFont, hudFont, clearUntil
    --[[
        The player overlay has its own size: the resolution factor times its own
        slider, never the menu's UI scale (as vstorage's and wanted's overlays,
        and driving's speedometer). The helpers it shares with the menu (icon,
        transport, volume, marquee) size themselves through `unit`, which is the
        menu's scale.f except while the overlay draws.
    ]]
    local function hudFactor()
        local k = tonumber(prefs.hudScale[0]) or 1
        if k ~= k then k = 1 end
        return scale.auto() * math.max(0.5, math.min(2.5, k))
    end
    local function hudUnit(v) return v * hudFactor() end
    local unit = scale.f
    local hudFill = imgui.ImVec4(0.08, 0.10, 0.13, 0.90)
    local iconRange = new.ImWchar[3](fa.min_range, fa.max_range, 0)
    -- The large placeholder glyphs get their own two-glyph font, so the atlas
    -- does not carry the whole icon set a second time at artwork size.
    local function codepoint(glyph)
        local a, b, c = glyph:byte(1, 3)
        return (a % 16) * 4096 + (b % 64) * 64 + c % 64
    end
    local disc, broadcast = codepoint(fa('COMPACT_DISC')), codepoint(fa('TOWER_BROADCAST'))
    local artRange = new.ImWchar[5](disc, disc, broadcast, broadcast, 0)
    local settingsName, hudName = 'Radio Settings', 'Radio Controls'
    local function tooltip(text) if imgui.IsItemHovered() then imgui.SetTooltip('%s', text) end end
    local function text(value) imgui.TextUnformatted(app.text(value or '')) end
    -- Radio's palette. Everything accent-coloured derives from the user's accent
    -- (see applyAccent); the rest are neutral surfaces and fixed state colours.
    local function rgba(r, g, b, a) return imgui.ImVec4(r, g, b, a or 1) end
    local function packed(c, alpha)
        return math.floor((alpha or c.w) * 255 + 0.5) * 16777216 + math.floor(c.z * 255 + 0.5) * 65536
            + math.floor(c.y * 255 + 0.5) * 256 + math.floor(c.x * 255 + 0.5)
    end
    local colors = {
        accent = rgba(0, 0, 0), accentHover = rgba(0, 0, 0), accentActive = rgba(0, 0, 0),
        accentSoft = rgba(0, 0, 0), accentRow = rgba(0, 0, 0), glow = rgba(0, 0, 0), loading = rgba(0, 0, 0),
        ink = rgba(1, 1, 1), clear = rgba(0, 0, 0, 0),
        ghostHover = rgba(1, 1, 1, 0.08), ghostActive = rgba(1, 1, 1, 0.14),
        panel = rgba(0.105, 0.11, 0.145), tile = rgba(0.165, 0.17, 0.22),
        track = rgba(1, 1, 1, 0.12), text = rgba(0.93, 0.93, 0.95), muted = rgba(0.60, 0.62, 0.68),
        live = rgba(0.95, 0.31, 0.34), warn = rgba(0.98, 0.72, 0.30), warnZone = rgba(0.98, 0.72, 0.30, 0.10),
        playing = rgba(0.38, 0.84, 0.60), paused = rgba(0.72, 0.64, 0.95),
        failed = rgba(0.95, 0.35, 0.36), stopped = rgba(0.60, 0.62, 0.68), ended = rgba(0.60, 0.62, 0.68),
    }
    local u32 = {}
    local function set(color, r, g, b, a) color.x, color.y, color.z, color.w = r, g, b, a or 1 end
    local function applyAccent()
        local a = prefs.accent
        local function unit(v) v = tonumber(v) or 0; return v ~= v and 0 or math.max(0, math.min(1, v)) end
        local r, g, b = unit(a.x), unit(a.y), unit(a.z)
        local function lift(v) return v + (1 - v) * 0.18 end
        set(colors.accent, r, g, b)
        set(colors.accentHover, lift(r), lift(g), lift(b))
        set(colors.accentActive, r * 0.85, g * 0.85, b * 0.85)
        set(colors.accentSoft, r, g, b, 0.18)
        set(colors.accentRow, r, g, b, 0.12)
        set(colors.glow, r, g, b, 0.07)
        set(colors.loading, r, g, b)
        -- The play glyph sits on the accent: dark on light accents, white on dark ones.
        local light = 0.299 * r + 0.587 * g + 0.114 * b > 0.6
        set(colors.ink, light and 0.08 or 1, light and 0.08 or 1, light and 0.1 or 1)
        for name, color in pairs(colors) do u32[name] = packed(color) end
        return {r, g, b}
    end
    applyAccent()
    -- The shared theme takes the same accent, as autobind passes its own: section
    -- headings, checkmarks, tabs and slider grabs follow it in Radio's context only.
    local function applyTheme() style.apply(applyAccent()) end
    local themeDirty = false
    local pA, pB = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
    -- The corner-flags argument is left out on purpose: it means different things
    -- in the 1.72 and 1.92.8 builds, and both round every corner without it.
    local function fill(dl, x1, y1, x2, y2, color, rounding)
        pA.x, pA.y, pB.x, pB.y = x1, y1, x2, y2
        -- Rounding a sliver this thin leaves an anti-aliasing seam on 1.72.
        if math.min(x2 - x1, y2 - y1) < 6 then rounding = 0 end
        dl:AddRectFilled(pA, pB, color, rounding or 0)
    end
    local function dot(dl, x, y, radius, color)
        pA.x, pA.y = x, y
        dl:AddCircleFilled(pA, radius, color, 16)
    end
    local function paintText(dl, x, y, color, value)
        pA.x, pA.y = x, y
        dl:AddText(pA, color, value)
    end
    local function pushGhost(active)
        imgui.PushStyleColor(imgui.Col.Button, active and colors.accentSoft or colors.clear)
        imgui.PushStyleColor(imgui.Col.ButtonHovered, colors.ghostHover)
        imgui.PushStyleColor(imgui.Col.ButtonActive, colors.ghostActive)
        imgui.PushStyleColor(imgui.Col.Text, active and colors.accent or colors.text)
    end
    local function icon(name, id, tip, size, active)
        pushGhost(active)
        local hit = imgui.Button(fa(name) .. '##' .. id, size or imgui.ImVec2(unit(30), unit(28)))
        imgui.PopStyleColor(4)
        tooltip(tip)
        return hit
    end
    local function primaryButton(caption, id, tip, size)
        imgui.PushStyleColor(imgui.Col.Button, colors.accent)
        imgui.PushStyleColor(imgui.Col.ButtonHovered, colors.accentHover)
        imgui.PushStyleColor(imgui.Col.ButtonActive, colors.accentActive)
        imgui.PushStyleColor(imgui.Col.Text, colors.ink)
        -- A squircle: a full half-height radius renders faceted at larger scales.
        imgui.PushStyleVarFloat(imgui.StyleVar.FrameRounding, size.y * 0.32)
        local hit = imgui.Button(caption .. '##' .. id, size)
        imgui.PopStyleVar(); imgui.PopStyleColor(4)
        tooltip(tip)
        return hit
    end
    -- Radio's faces, added in akacross.app's boot and re-bake order: the menu face with
    -- Cyrillic and the Font Awesome 6 icons merged, the artwork glyphs, large and small.
    local function buildFonts(atlasFonts, built)
        local fontPath = built.fontPath
        largeFont, smallFont, artFont = nil, nil, nil
        local size = scale.font(14)
        if fontPath then atlasFonts:AddFontFromFileTTF(fontPath, size, nil, atlasFonts:GetGlyphRangesCyrillic())
        else atlasFonts:AddFontDefault() end
        local conf = imgui.ImFontConfig()
        conf.MergeMode, conf.PixelSnapH = true, true
        atlasFonts:AddFontFromMemoryCompressedBase85TTF(fa.get_font_data_base85('solid'), size, conf, iconRange)
        artFont = atlasFonts:AddFontFromMemoryCompressedBase85TTF(fa.get_font_data_base85('solid'), scale.font(44), nil, artRange)
        if fontPath then
            largeFont = atlasFonts:AddFontFromFileTTF(fontPath, scale.font(22), nil, atlasFonts:GetGlyphRangesCyrillic())
            smallFont = atlasFonts:AddFontFromFileTTF(fontPath, scale.font(11), nil, atlasFonts:GetGlyphRangesCyrillic())
        end
        -- The player overlay's face, at its own size, with the icons merged into it.
        hudFont = nil
        if fontPath then
            local hudSize = math.max(6, 14 * hudFactor())
            hudFont = atlasFonts:AddFontFromFileTTF(fontPath, hudSize, nil, atlasFonts:GetGlyphRangesCyrillic())
            local hudConf = imgui.ImFontConfig()
            hudConf.MergeMode, hudConf.PixelSnapH = true, true
            atlasFonts:AddFontFromMemoryCompressedBase85TTF(fa.get_font_data_base85('solid'), hudSize, hudConf, iconRange)
        end
    end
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
    local function volumeControl(id, width, height)
        local p = app.radio().player
        height = height or unit(28)
        imgui.PushIDStr(id)
        local symbol = (p.muted or p.volume == 0) and 'VOLUME_XMARK' or (p.volume < 0.5 and 'VOLUME_LOW' or 'VOLUME_HIGH')
        if icon(symbol, 'mute', p.muted and 'Unmute' or 'Mute', imgui.ImVec2(height + unit(2), height), p.muted) then app.mute() end
        imgui.SameLine()
        -- Past 100% the slider boosts: that zone is tinted, the grab and readout
        -- change, and the wheel pauses at 100% before going over (see player:volume).
        local maximum, boosted = tonumber(app.maxVolume) or 1.5, p.volume > 1
        volume[0] = p.volume * 100
        local padding = math.max(0, (height - imgui.GetTextLineHeight()) / 2)
        imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, imgui.ImVec2(unit(4), padding))
        imgui.PushStyleColor(imgui.Col.SliderGrab, boosted and colors.warn or colors.accent)
        imgui.PushStyleColor(imgui.Col.SliderGrabActive, boosted and colors.warn or colors.accentHover)
        imgui.PushItemWidth(math.max(1, math.min(width or unit(110), imgui.GetContentRegionAvail().x)))
        if imgui.SliderFloat('##volume', volume, 0, maximum * 100, boosted and '%.0f%% boost' or '%.0f%%') then
            app.setVolume(volume[0] / 100)
        end
        local hovered = imgui.IsItemHovered()
        local low, high = imgui.GetItemRectMin(), imgui.GetItemRectMax()
        if hovered then
            imgui.SetTooltip('%s', ('Volume: %d%%%s (wheel: 5%%)'):format(math.floor(p.volume * 100 + 0.5),
                boosted and ', boosted - may distort' or ''))
            local wheel = imgui.GetIO().MouseWheel
            if wheel ~= 0 then app.setVolume(p.volume + wheel * 0.05, true) end
        end
        if maximum > 1 then
            local dl, x = imgui.GetWindowDrawList(), low.x + (high.x - low.x) / maximum
            fill(dl, x, low.y, high.x, high.y, packed(colors.warnZone), imgui.GetStyle().FrameRounding)
            fill(dl, x, low.y + unit(3), x + 1, high.y - unit(3), packed(colors.warn, 0.6))
        end
        imgui.PopItemWidth(); imgui.PopStyleColor(2); imgui.PopStyleVar(); imgui.PopID()
    end
    -- The seek row is a transparent slider over a painted track, so dragging keeps
    -- ImGui's preview-then-seek-on-release behavior while reading as a progress bar.
    -- Time columns are sized by the total, so the elapsed text never shifts the bar.
    local function seekControl(p)
        if seekGeneration ~= p.generation then draggingSeek, seekGeneration = false, p.generation end
        if not draggingSeek then seekValue[0] = p.elapsed end
        local shown = draggingSeek and seekValue[0] or p.elapsed
        local elapsedText, totalText = app.formatTime(shown), app.formatTime(p.duration)
        local rowY, height = imgui.GetCursorPosY(), imgui.GetFrameHeight()
        if smallFont then imgui.PushFont(smallFont) end
        local column, textY = imgui.CalcTextSize(totalText).x, rowY + (height - imgui.GetTextLineHeight()) / 2
        imgui.SetCursorPosY(textY)
        imgui.SetCursorPosX(imgui.GetCursorPosX() + column - imgui.CalcTextSize(elapsedText).x)
        imgui.TextColored(colors.muted, '%s', elapsedText)
        if smallFont then imgui.PopFont() end
        imgui.SameLine(); imgui.SetCursorPosY(rowY)
        local knob = scale.f(6)
        imgui.PushStyleColor(imgui.Col.FrameBg, colors.clear)
        imgui.PushStyleColor(imgui.Col.FrameBgHovered, colors.clear)
        imgui.PushStyleColor(imgui.Col.FrameBgActive, colors.clear)
        imgui.PushStyleColor(imgui.Col.SliderGrab, colors.clear)
        imgui.PushStyleColor(imgui.Col.SliderGrabActive, colors.clear)
        imgui.PushStyleVarFloat(imgui.StyleVar.GrabMinSize, knob * 2)
        imgui.PushItemWidth(math.max(scale.f(60), imgui.GetContentRegionAvail().x - column - imgui.GetStyle().ItemSpacing.x))
        imgui.SliderFloat('##seek', seekValue, 0, p.duration, '')
        imgui.PopItemWidth(); imgui.PopStyleVar(); imgui.PopStyleColor(5)
        local active, hovered = imgui.IsItemActive(), imgui.IsItemHovered()
        local low, high = imgui.GetItemRectMin(), imgui.GetItemRectMax()
        if hovered or active then imgui.SetTooltip('%s', app.formatTime(seekValue[0])) end
        if draggingSeek and not active then app.seek(seekValue[0]) end
        draggingSeek = active
        -- Match the slider's own value-to-x mapping: 2 px grab padding plus half the grab.
        local dl, center = imgui.GetWindowDrawList(), (low.y + high.y) / 2
        local x1, x2 = low.x + 2 + knob, high.x - 2 - knob
        local ratio = p.duration > 0 and math.max(0, math.min(1, (draggingSeek and seekValue[0] or p.elapsed) / p.duration)) or 0
        local thick = scale.f((hovered or active) and 3 or 2)
        fill(dl, x1, center - thick, x2, center + thick, u32.track, thick)
        fill(dl, x1, center - thick, x1 + (x2 - x1) * ratio, center + thick, u32.accent, thick)
        dot(dl, x1 + (x2 - x1) * ratio, center, (hovered or active) and knob or knob * 0.75, u32.text)
        -- Text after a framed item inherits its frame-padding baseline offset.
        imgui.SameLine(); imgui.SetCursorPosY(textY - imgui.GetStyle().FramePadding.y)
        if smallFont then imgui.PushFont(smallFont) end
        imgui.TextColored(colors.muted, '%s', totalText)
        if smallFont then imgui.PopFont() end
    end
    -- Rows without a seekable duration still say what is going on: a live stream,
    -- a connection in progress, the last error, or how to start.
    local function statusLine(p)
        local rowY, height = imgui.GetCursorPosY(), imgui.GetFrameHeight()
        local textY = rowY + (height - imgui.GetTextLineHeight()) / 2
        if p.state == 'failed' then
            imgui.SetCursorPosY(textY)
            imgui.TextColored(colors.failed, '%s', fa('CIRCLE_EXCLAMATION') .. '  ' .. app.text(p.lastError or 'Playback failed'))
            tooltip(app.text(p.lastError or 'Playback failed'))
        elseif p.state == 'loading' then
            imgui.SetCursorPosY(textY)
            imgui.TextColored(colors.loading, '%s', (p.kind == 'radio' and 'Connecting to the station' or 'Opening the track')
                .. string.rep('.', math.floor(imgui.GetTime() * 3) % 4))
        elseif p.kind == 'radio' and (p.state == 'playing' or p.state == 'paused') then
            local dl, origin = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
            local badge = imgui.CalcTextSize('LIVE').x + scale.f(22)
            imgui.InvisibleButton('##live', imgui.ImVec2(badge, height))
            tooltip('This stream has no finite seekable duration.')
            local top, bottom = origin.y + scale.f(3), origin.y + height - scale.f(3)
            fill(dl, origin.x, top, origin.x + badge, bottom, packed(colors.live, 0.18), (bottom - top) / 2)
            -- A slow pulse while audio is actually flowing; steady when paused.
            local pulse = p.state == 'playing' and 0.55 + 0.45 * math.abs(math.sin(imgui.GetTime() * 2.2)) or 1
            dot(dl, origin.x + scale.f(9), (top + bottom) / 2, scale.f(3), packed(colors.live, pulse))
            paintText(dl, origin.x + scale.f(16), origin.y + (height - imgui.GetTextLineHeight()) / 2, u32.live, 'LIVE')
            imgui.SameLine(); imgui.SetCursorPosY(textY)
            imgui.TextColored(colors.muted, '%s', p.elapsed > 0 and ('Live stream  |  listening ' .. app.formatTime(p.elapsed)) or 'Live stream')
        else
            imgui.SetCursorPosY(textY)
            imgui.TextColored(colors.muted, '%s', p.item and 'Stopped. Press play to listen again.' or 'Pick a station or a track to start listening.')
        end
    end
    local function transport(compact)
        local options = app.radio().player
        local small, big = unit(compact and 22 or 32), unit(compact and 22 or 44)
        local smallSize, bigSize = imgui.ImVec2(small, small), imgui.ImVec2(big, big)
        local top, inset = imgui.GetCursorPosY(), (big - small) / 2
        local function nextSlot(first) if not first then imgui.SameLine() end; imgui.SetCursorPosY(top + inset) end
        if not compact then
            nextSlot(true)
            if icon('SHUFFLE', 'shuffle', options.shuffle and 'Shuffle on' or 'Shuffle off', smallSize, options.shuffle) then app.setShuffle() end
        end
        nextSlot(compact)
        if icon('BACKWARD_STEP', 'previous', 'Previous; restart after 3 seconds', smallSize) then app.previous() end
        imgui.SameLine(); imgui.SetCursorPosY(top)
        local playGlyph, playTip = options.pause_play and 'PAUSE' or 'PLAY', options.pause_play and 'Pause' or 'Play'
        -- The HUD stays minimal: its play button is an accent-tinted ghost, not a filled disc.
        if compact then
            if icon(playGlyph, 'play', playTip, bigSize, true) then app.playPause() end
        elseif primaryButton(fa(playGlyph), 'play', playTip, bigSize) then app.playPause() end
        nextSlot()
        if icon('FORWARD_STEP', 'next', 'Next', smallSize) then app.next() end
        if not compact then
            nextSlot()
            if icon('REPEAT', 'repeat', 'Repeat: ' .. options.repeat_mode .. ' (click to cycle)', smallSize, options.repeat_mode ~= 'off') then app.cycleRepeat() end
            if options.repeat_mode == 'one' then
                -- A badge on the button, not a label beside it, keeps the row width stable.
                local corner = imgui.GetItemRectMax()
                if smallFont then imgui.PushFont(smallFont) end
                paintText(imgui.GetWindowDrawList(), corner.x - unit(9), corner.y - unit(14), u32.accent, '1')
                if smallFont then imgui.PopFont() end
            end
        end
        return top, big
    end
    -- The player's artwork: the cover cropped to a square, or a deliberate
    -- placeholder for missing, loading and unreadable artwork.
    local function artworkTile(p, size)
        local dl, origin = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        local texture = artworkIdentity and artworkTexture[artworkIdentity]
        local state = displayedArtwork
        local rounding = scale.f(10)
        if texture and state then
            local u0, v0, u1, v1 = 0, 0, 1, 1
            local width, height = tonumber(state.width) or 1, tonumber(state.height) or 1
            if width > height then u0, u1 = (1 - height / width) / 2, 1 - (1 - height / width) / 2
            elseif height > width then v0, v1 = (1 - width / height) / 2, 1 - (1 - width / height) / 2 end
            fill(dl, origin.x - 1, origin.y - 1, origin.x + size + 1, origin.y + size + 1, u32.tile, rounding)
            imgui.Image(texture, imgui.ImVec2(size, size), imgui.ImVec2(u0, v0), imgui.ImVec2(u1, v1))
            return
        end
        fill(dl, origin.x, origin.y, origin.x + size, origin.y + size, u32.tile, rounding)
        local loading = state and state.status == 'loading'
        local failed = state and (state.error or (artworkIdentity and artworkLoader.failed[artworkIdentity]))
        imgui.BeginGroup()
        imgui.Dummy(imgui.ImVec2(size, size))
        local glyph = fa(p.kind == 'radio' and 'TOWER_BROADCAST' or 'COMPACT_DISC')
        if artFont then imgui.PushFont(artFont) end
        local glyphSize = imgui.CalcTextSize(glyph)
        local glyphY = origin.y + (size - glyphSize.y) / 2 - scale.f(8)
        paintText(dl, origin.x + (size - glyphSize.x) / 2, glyphY, loading and u32.loading or u32.muted, glyph)
        if artFont then imgui.PopFont() end
        if loading then
            -- A short bar sweeping along the bottom edge while the cover is read.
            local span, t = size * 0.3, (imgui.GetTime() * 0.8) % 1
            local x = origin.x + (size + span) * t - span
            local bottom = origin.y + size - scale.f(6)
            fill(dl, math.max(origin.x + rounding, x), bottom - scale.f(2), math.min(origin.x + size - rounding, x + span), bottom,
                u32.loading, scale.f(1))
        end
        local caption = loading and 'Loading artwork' or failed and 'Artwork unavailable' or 'No artwork'
        if smallFont then imgui.PushFont(smallFont) end
        local captionWidth = imgui.CalcTextSize(caption).x
        paintText(dl, origin.x + (size - captionWidth) / 2, glyphY + glyphSize.y + scale.f(8), u32.muted, caption)
        if smallFont then imgui.PopFont() end
        imgui.EndGroup()
        if failed and type(state.error) == 'string' then tooltip(state.error) end
    end
    local stateLabels = {playing = 'Playing', paused = 'Paused', loading = 'Loading', failed = 'Failed', stopped = 'Stopped', ended = 'Ended'}
    local function statePill(p, right)
        local caption = stateLabels[p.state] or p.state
        local dl = imgui.GetWindowDrawList()
        local pad, height = scale.f(8), imgui.GetTextLineHeight() + scale.f(6)
        -- Sized for the widest label, so a state change never moves the title.
        local width = imgui.CalcTextSize('Stopped').x + pad * 2 + scale.f(10)
        imgui.SameLine(right - width); imgui.SetCursorPosY(imgui.GetCursorPosY() - scale.f(3))
        local origin = imgui.GetCursorScreenPos()
        imgui.InvisibleButton('##state', imgui.ImVec2(width, height))
        tooltip(p.lastError or ('Backend: ' .. (p.backend or 'not opened')))
        local color = colors[p.state] or colors.stopped
        fill(dl, origin.x, origin.y, origin.x + width, origin.y + height, packed(color, 0.16), height / 2)
        dot(dl, origin.x + pad + scale.f(2), origin.y + height / 2, scale.f(3), packed(color))
        paintText(dl, origin.x + pad + scale.f(10), origin.y + scale.f(3), packed(color), caption)
    end
    local function marquee(id, value, width, height)
        if imgui.BeginChild(id, imgui.ImVec2(width, height), false,
            imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse + imgui.WindowFlags.NoInputs) then
            local overflow = math.max(0, imgui.CalcTextSize(value).x - width)
            -- Only text that does not fit moves: it rests at its start, then scrolls slowly.
            if overflow > 0 then
                local speed, hold = unit(24), 2
                local phase = imgui.GetTime() % ((overflow + width * 0.5) / speed + hold)
                imgui.SetCursorPosX(imgui.GetCursorPosX() - math.max(0, phase - hold) * speed)
            end
            imgui.TextUnformatted(value)
        end
        imgui.EndChild()
    end
    local function nowPlaying()
        local p = app.player
        local metadata = p.metadata or {}
        imgui.PushIDStr('now')
        local dl, origin = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        local width = imgui.GetContentRegionAvail().x
        -- The gap clears the artwork's tinted band, not just the cover itself.
        local pad, art, gap = scale.f(14), scale.f(148), scale.f(30)
        local height = art + pad * 2
        fill(dl, origin.x, origin.y, origin.x + width, origin.y + height, u32.panel, scale.f(12))
        fill(dl, origin.x, origin.y, origin.x + art + pad * 2, origin.y + height, u32.glow, scale.f(12))
        imgui.SetCursorScreenPos(imgui.ImVec2(origin.x + pad, origin.y + pad))
        artworkTile(p, art)
        imgui.SameLine(0, gap)
        imgui.PushStyleColor(imgui.Col.ChildBg, colors.clear)
        if imgui.BeginChild('##nowInfo', imgui.ImVec2(math.max(scale.f(200), width - art - pad * 2 - gap), art), false,
            imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse) then
            local right = imgui.GetCursorPosX() + imgui.GetContentRegionAvail().x
            -- Kicker: what is playing and where it sits in its list.
            local list = p.kind == 'radio' and app.radio().stations or app.radio().music
            local kicker = p.kind == 'radio' and 'RADIO STATION' or p.kind == 'music' and 'LOCAL MUSIC' or 'RADIO'
            if p.kind and p.index and #list > 0 then kicker = kicker .. '  |  ' .. p.index .. ' OF ' .. #list end
            if smallFont then imgui.PushFont(smallFont) end
            imgui.SetCursorPosY(imgui.GetCursorPosY() + scale.f(4))
            imgui.TextColored(colors.accent, '%s', kicker)
            statePill(p, right)
            if smallFont then imgui.PopFont() end
            local title = app.text(metadata.title or 'Choose your music')
            if largeFont then imgui.PushFont(largeFont) end
            marquee('##currentTitle', title, right - imgui.GetCursorPosX(), imgui.GetTextLineHeight() + scale.f(2))
            if largeFont then imgui.PopFont() end
            tooltip(title)
            local subtitle
            if p.kind == 'radio' and p.item then
                local station = (p.item.name == 'New station' and metadata.station and metadata.station ~= '') and metadata.station or p.item.name
                subtitle = metadata.artist and metadata.artist ~= '' and (metadata.artist .. '  |  ' .. station) or station
            elseif p.kind == 'music' and p.item then
                local track = app.track(p.item)
                subtitle = (metadata.artist and metadata.artist ~= '' and metadata.artist or track.artist) .. '  |  ' .. track.album
            end
            imgui.TextColored(colors.muted, '%s', app.text(subtitle or 'Stations, your library and the queue live in the tabs below.'))
            -- Pin progress and transport to the bottom edge of the artwork.
            local transportHeight = scale.f(44)
            local bottom = art - transportHeight - imgui.GetFrameHeight() - imgui.GetStyle().ItemSpacing.y
            imgui.SetCursorPosY(math.max(imgui.GetCursorPosY(), bottom))
            if p.seekable then seekControl(p) else statusLine(p) end
            local top, rowHeight = transport(false)
            local secondary = imgui.ImVec2(scale.f(32), scale.f(32))
            local inset = (rowHeight - secondary.y) / 2
            imgui.SameLine(0, scale.f(16)); imgui.SetCursorPosY(top + inset)
            if icon('STOP', 'stop', 'Stop and release audio', secondary) then app.stop() end
            -- Skips keep their place when they cannot act, so the row never reflows.
            if not p.seekable then imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, 0.35) end
            imgui.SameLine(); imgui.SetCursorPosY(top + inset)
            if icon('ROTATE_LEFT', 'back10', 'Back 10 seconds', secondary) and p.seekable then app.skip(-10) end
            imgui.SameLine(); imgui.SetCursorPosY(top + inset)
            if icon('ROTATE_RIGHT', 'forward10', 'Forward 10 seconds', secondary) and p.seekable then app.skip(10) end
            if not p.seekable then imgui.PopStyleVar() end
            local sliderWidth = math.max(scale.f(60), math.min(scale.f(150), right - imgui.GetCursorPosX() - scale.f(250)))
            local volumeWidth = scale.f(30) + imgui.GetStyle().ItemSpacing.x + sliderWidth
            imgui.SameLine(right - volumeWidth); imgui.SetCursorPosY(top + (rowHeight - scale.f(28)) / 2)
            volumeControl('mainVolume', sliderWidth)
        end
        imgui.EndChild()
        imgui.PopStyleColor()
        -- Leave the cursor below the panel through an item, as ImGui requires.
        imgui.SetCursorScreenPos(imgui.ImVec2(origin.x, origin.y + height))
        imgui.Dummy(imgui.ImVec2(0, scale.f(4)))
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
    -- Every list shares one row layout. Icons and text are centred on the row
    -- height; the label is a full-height selectable (hover, selection, double-click,
    -- drag and drop) with its title and muted detail painted on top; trailing
    -- actions sit at the right edge so the columns line up from row to row.
    local ROW, ROW2, ROW_ICON = 32, 44, 26
    local function rowIcon(top, height, glyph, id, tip, first, active)
        if not first then imgui.SameLine() end
        local size = scale.f(ROW_ICON)
        imgui.SetCursorPosY(top + (height - size) / 2)
        return icon(glyph, id, tip, imgui.ImVec2(size, size), active)
    end
    local function trailingWidth(count)
        local spacing = imgui.GetStyle().ItemSpacing.x
        return count > 0 and count * (scale.f(ROW_ICON) + spacing) + spacing or 0
    end
    -- Ends a row whose last item sat below its top. On 1.72 the next line starts
    -- from the LAST item's y, so an inset icon would push every following row down;
    -- a zero-width item at the row top settles the line at exactly one row height.
    local function rowEnd(top, height)
        imgui.SameLine(); imgui.SetCursorPosY(top); imgui.Dummy(imgui.ImVec2(0, height))
    end
    local function rowLabel(top, height, opts, first)
        if not first then imgui.SameLine() end
        imgui.SetCursorPosY(top)
        local width = math.max(scale.f(60), imgui.GetContentRegionAvail().x - trailingWidth(opts.actions or 0))
        if opts.selected then
            -- The selected row: a soft accent wash and an edge marker, not a solid block.
            imgui.PushStyleColor(imgui.Col.Header, colors.accentRow)
            imgui.PushStyleColor(imgui.Col.HeaderHovered, colors.accentSoft)
            imgui.PushStyleColor(imgui.Col.HeaderActive, colors.accentSoft)
        end
        local clicked = imgui.Selectable('##row', opts.selected == true, 0, imgui.ImVec2(width, height))
        if opts.selected then imgui.PopStyleColor(3) end
        local double = imgui.IsItemHovered() and imgui.IsMouseDoubleClicked(0)
        if opts.tip then tooltip(opts.tip) end
        local low, high = imgui.GetItemRectMin(), imgui.GetItemRectMax()
        local dl, line, pad = imgui.GetWindowDrawList(), imgui.GetTextLineHeight(), scale.f(10)
        if opts.selected then
            fill(dl, low.x, low.y + scale.f(4), low.x + scale.f(3), high.y - scale.f(4), u32.accent, scale.f(2))
        end
        local x, middle = low.x + pad, low.y + (height - line) / 2
        if opts.lead then
            local leadWidth = opts.leadWidth or imgui.CalcTextSize(opts.lead).x
            paintText(dl, x + leadWidth - imgui.CalcTextSize(opts.lead).x, middle, opts.leadColor or u32.muted, opts.lead)
            x = x + leadWidth + pad
        end
        local noteWidth = opts.note and imgui.CalcTextSize(opts.note).x or 0
        local right = high.x - pad - (noteWidth > 0 and noteWidth + pad or 0)
        pA.x, pA.y, pB.x, pB.y = x, low.y, math.max(x, right), high.y
        dl:PushClipRect(pA, pB, true)
        if opts.detail then
            local y = low.y + (height - line * 2 - scale.f(3)) / 2
            paintText(dl, x, y, opts.titleColor or u32.text, opts.title)
            paintText(dl, x, y + line + scale.f(3), u32.muted, opts.detail)
        else
            paintText(dl, x, middle, opts.titleColor or u32.text, opts.title)
        end
        dl:PopClipRect()
        if opts.note then paintText(dl, high.x - pad - noteWidth, middle, u32.muted, opts.note) end
        return clicked, double
    end
    local function dragHandle(kind, i, top, height)
        rowIcon(top, height, 'GRIP_VERTICAL', 'drag', 'Drag to reorder', true)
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
    local function actionButton(caption, id, tip, primary)
        if primary then
            imgui.PushStyleColor(imgui.Col.Button, colors.accent)
            imgui.PushStyleColor(imgui.Col.ButtonHovered, colors.accentHover)
            imgui.PushStyleColor(imgui.Col.ButtonActive, colors.accentActive)
            imgui.PushStyleColor(imgui.Col.Text, colors.ink)
        end
        local hit = imgui.Button(caption .. '##' .. id)
        if primary then imgui.PopStyleColor(4) end
        if tip then tooltip(tip) end
        return hit
    end
    -- A toolbar: caption on the left, icon actions pinned to the right edge.
    local function toolbar(caption, color)
        local top, height = imgui.GetCursorPosY(), scale.f(ROW)
        imgui.SetCursorPosY(top + (height - imgui.GetTextLineHeight()) / 2)
        imgui.TextColored(color or colors.muted, '%s', caption)
        return top, height
    end
    local function toolbarIcons(top, height, count)
        local start = imgui.GetWindowContentRegionMax().x - count * scale.f(ROW_ICON) - (count - 1) * imgui.GetStyle().ItemSpacing.x
        imgui.SameLine(start); imgui.SetCursorPosY(top + (height - scale.f(ROW_ICON)) / 2)
    end
    local function emptyState(glyph, message)
        imgui.Dummy(imgui.ImVec2(0, scale.f(16)))
        local x, avail = imgui.GetCursorPosX(), imgui.GetContentRegionAvail().x
        local mark = fa(glyph)
        imgui.SetCursorPosX(x + (avail - imgui.CalcTextSize(mark).x) / 2)
        imgui.TextColored(colors.muted, '%s', mark)
        imgui.SetCursorPosX(x + math.max(0, (avail - imgui.CalcTextSize(message).x) / 2))
        imgui.TextColored(colors.muted, '%s', message)
    end
    local function hostOf(url) return url:match('^%a+://([^/?#]+)') or url end
    -- Rows sit close together, as a list rather than a stack of separate controls;
    -- the full-height hover fills the space. Returns the outer spacing for forms.
    local function beginRows()
        local spacing = imgui.GetStyle().ItemSpacing
        local x, y = spacing.x, spacing.y
        imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, imgui.ImVec2(x, scale.f(2)))
        return x, y
    end
    local function drawStations()
        app.radio().player.music_player = 1
        local stations = app.radio().stations
        style.section('Stations')
        local top, height = toolbar(#stations == 1 and '1 station' or #stations .. ' stations')
        toolbarIcons(top, height, 1)
        if icon('PLUS', 'addStation', 'Add station', imgui.ImVec2(scale.f(ROW_ICON), scale.f(ROW_ICON))) then
            stations[#stations + 1] = {station = '', name = 'New station'}; editing[stations[#stations]] = true
        end
        rowEnd(top, height)
        if #stations == 0 then emptyState('TOWER_BROADCAST', 'No stations yet. Add one with the + button.') end
        local deleted, moved
        local spacingX, spacingY = beginRows()
        for i, item in ipairs(stations) do
            imgui.PushIDInt(i)
            local rowTop, rowHeight = imgui.GetCursorPosY(), scale.f(ROW2)
            dragHandle('radio', i, rowTop, rowHeight)
            if rowIcon(rowTop, rowHeight, 'PLAY', 'stationPlay', 'Play station') then app.play('radio', i) end
            local active = app.player.kind == 'radio' and app.player.item == item
            local detail = active and app.player.lastTitle and (fa('MUSIC') .. '  ' .. app.player.metadata.title)
                or (item.station ~= '' and hostOf(item.station) or 'No stream URL yet')
            local _, double = rowLabel(rowTop, rowHeight, {selected = active, title = app.text(item.name),
                detail = app.text(detail), actions = 2, tip = app.text(item.station)})
            if double then app.play('radio', i) end
            moved = dropTarget('radio', i) or moved
            if rowIcon(rowTop, rowHeight, 'PEN_TO_SQUARE', 'editStation', 'Edit name, URL and artwork', false, editing[item]) then
                editing[item] = not editing[item]
            end
            if rowIcon(rowTop, rowHeight, 'TRASH', 'deleteStation', 'Delete station') then deleted = i end
            rowEnd(rowTop, rowHeight)
            if editing[item] then
                imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, imgui.ImVec2(spacingX, spacingY))
                local indent = scale.f(ROW_ICON * 2) + spacingX * 2
                imgui.Indent(indent)
                local width = math.max(scale.f(100), imgui.GetContentRegionAvail().x - scale.f(170))
                edit(item, 'name', 'Name', width); edit(item, 'station', 'Stream URL', width)
                edit(item, 'artwork', 'Artwork path or URL', width)
                imgui.Unindent(indent)
                imgui.Spacing()
                imgui.PopStyleVar()
            end
            imgui.PopID()
        end
        imgui.PopStyleVar()
        if deleted then local item = stations[deleted]; edits[item], editing[item] = nil, nil; app.remove('radio', deleted)
        elseif moved then app.reorder(unpack(moved)) end
    end
    -- A row's strings, made once per item rather than every frame: app.text
    -- checks UTF-8 a byte at a time, and each row wanted four strings (the
    -- tooltip's full path among them) hovered or not - /perf had the Library
    -- tab at 0.65 ms and 1.7 MB/s a frame. Dropped when the library, its tags
    -- or a learned duration change (app.textRevision).
    local rowText, rowTextRevision = setmetatable({}, {__mode = 'k'}), nil
    local function cachedRow(item, make)
        local revision = app.textRevision and app.textRevision() or 0
        if revision ~= rowTextRevision then rowText, rowTextRevision = setmetatable({}, {__mode = 'k'}), revision end
        local row = rowText[item]
        if not row then row = make(item); rowText[item] = row end
        return row
    end
    local function makeTrackRow(item)
        local track = app.track(item)
        local duration = app.duration(item)
        return {title = app.text(track.title), detail = app.text(track.artist .. '  |  ' .. track.album),
            note = track.format .. '  ' .. (duration and app.formatTime(duration) or '--:--'),
            tip = app.text(track.title .. '\n' .. track.artist .. '\n' .. track.album .. '\n' .. item.file)}
    end
    local function makeAlbumRow(album)
        return {title = app.text(album.name), detail = app.text(album.artist), note = tostring(album.count),
            tip = app.text(album.name .. '\n' .. album.artist)}
    end
    -- Two-line track rows: title, then artist and album; format and duration on the right.
    local function trackRow(item, top, height, opts)
        local row = cachedRow(item, makeTrackRow)
        opts.title, opts.detail, opts.note, opts.tip = row.title, row.detail, row.note, row.tip
        return rowLabel(top, height, opts, opts.first)
    end
    local albumOpts = {}
    local function drawLibrary()
        app.radio().player.music_player = 2
        style.section('Your music')
        local padding = math.max(0, (scale.f(28) - imgui.GetTextLineHeight()) / 2)
        imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, imgui.ImVec2(scale.f(4), padding))
        imgui.AlignTextToFramePadding(); imgui.TextColored(colors.muted, '%s', fa('MAGNIFYING_GLASS')); imgui.SameLine()
        imgui.PushItemWidth(math.max(scale.f(140), imgui.GetContentRegionAvail().x
            - scale.f(28) - imgui.GetStyle().ItemSpacing.x))
        imgui.InputText('##search', search, ffi.sizeof(search)); imgui.PopItemWidth(); imgui.PopStyleVar()
        tooltip('Search titles, artists, albums or filenames')
        local query = ffi.string(search)
        imgui.SameLine()
        if icon('ARROWS_ROTATE', 'sync', 'Rescan folders and read music tags', imgui.ImVec2(scale.f(28), scale.f(28))) then app.scan(false) end
        local completed, indexed, busy, err = app.indexing()
        if busy then imgui.TextColored(colors.loading, '%s', ('Reading music tags: %d / %d'):format(completed, indexed))
        elseif err then imgui.TextColored(colors.failed, '%s', 'Tags unavailable'); tooltip(err) end
        local albums = app.albums()
        local selected
        for _, album in ipairs(albums) do if album.key == albumSelection then selected = album end end
        if albumSelection ~= '' and not selected then albumSelection = '' end
        local items, available, total = app.library(query, albumSelection, musicSort)
        imgui.PushStyleColor(imgui.Col.ChildBg, colors.panel)
        imgui.PushStyleVarFloat(imgui.StyleVar.ChildRounding, scale.f(8))
        if imgui.BeginChild('##albums', imgui.ImVec2(scale.f(190), 0), false) then
            imgui.Dummy(imgui.ImVec2(0, scale.f(2)))
            imgui.SetCursorPosX(imgui.GetCursorPosX() + scale.f(4))
            imgui.TextColored(colors.muted, '%s', 'ALBUMS')
            local height = scale.f(ROW2)
            beginRows()
            if rowLabel(imgui.GetCursorPosY(), scale.f(ROW), {selected = albumSelection == '', title = 'All music',
                note = tostring(total)}, true) then albumSelection = '' end
            for i, album in ipairs(albums) do
                imgui.PushIDInt(i)
                local row = cachedRow(album, makeAlbumRow)
                albumOpts.selected, albumOpts.title, albumOpts.detail, albumOpts.note, albumOpts.tip =
                    albumSelection == album.key, row.title, row.detail, row.note, row.tip
                if rowLabel(imgui.GetCursorPosY(), height, albumOpts, true) then
                    albumSelection = album.key
                end
                imgui.PopID()
            end
            imgui.PopStyleVar()
        end
        imgui.EndChild(); imgui.PopStyleVar(); imgui.PopStyleColor(); imgui.SameLine()
        if imgui.BeginChild('##tracks', imgui.ImVec2(0, 0), false) then
            if actionButton(fa('PLAY') .. '  Play selection', 'playSelection', 'Queue and play these matching tracks in order', true) then
                app.playAll(query, albumSelection, musicSort)
            end
            imgui.SameLine()
            if actionButton(fa('PLUS') .. '  Add all', 'addAll', 'Add all matching tracks to the end of the queue') then
                app.addAll(query, albumSelection, musicSort)
            end
            local comboWidth = scale.f(110)
            local sortX = imgui.GetWindowContentRegionMax().x - comboWidth - imgui.CalcTextSize('Sort').x - imgui.GetStyle().ItemSpacing.x
            imgui.SameLine(sortX); imgui.AlignTextToFramePadding(); imgui.TextColored(colors.muted, '%s', 'Sort')
            imgui.SameLine(); imgui.PushItemWidth(comboWidth)
            if imgui.BeginCombo('##sort', musicSort:sub(1, 1):upper() .. musicSort:sub(2)) then
                for _, sort in ipairs({'album', 'artist', 'title'}) do
                    if imgui.Selectable(sort:sub(1, 1):upper() .. sort:sub(2), sort == musicSort) then musicSort = sort end
                end
                imgui.EndCombo()
            end
            imgui.PopItemWidth()
            imgui.TextColored(colors.muted, '%s', ('%d matching  |  %d available of %d tracks'):format(#items, available, total))
            if #items == 0 then
                emptyState('COMPACT_DISC', total == 0 and 'No music found yet. Add a folder, then Sync.'
                    or 'Nothing matches. Clear the search or pick another album.')
            end
            local height = scale.f(ROW2)
            beginRows()
            drawList(items, function(i, item)
                imgui.PushIDInt(i)
                local top = imgui.GetCursorPosY()
                local _, double = trackRow(item, top, height, {actions = 3, first = true})
                if double then app.enqueue(item, true, true) end
                if rowIcon(top, height, 'PLAY', 'libraryPlay', 'Play now') then app.enqueue(item, true, true) end
                if rowIcon(top, height, 'PLUS', 'add', 'Add to queue') then app.enqueue(item) end
                if rowIcon(top, height, 'ARROW_TURN_DOWN', 'playNext', 'Play next') then app.enqueue(item, true) end
                rowEnd(top, height)
                imgui.PopID()
            end, height)
            imgui.PopStyleVar()
        end
        imgui.EndChild()
    end
    local function drawQueue()
        app.radio().player.music_player = 3
        style.section('Up next')
        local count, duration, known = app.queueSummary()
        local armed = clearUntil and imgui.GetTime() < clearUntil
        local summary = armed and 'Click the trash again within 3 seconds to clear the queue.'
            or ('%d %s  |  %s%s'):format(count, count == 1 and 'track' or 'tracks', app.formatTime(duration), known < count and ' known' or '')
        local top, height = toolbar(summary, armed and colors.failed or colors.muted)
        toolbarIcons(top, height, 2)
        local size = imgui.ImVec2(scale.f(ROW_ICON), scale.f(ROW_ICON))
        if icon('SHUFFLE', 'shuffleQueue', 'Reorder the queue randomly', size) then app.shuffleQueue() end
        imgui.SameLine()
        if icon('TRASH', 'clearQueue', armed and 'Click again to clear the queue' or 'Clear queue', size, armed) then
            if armed then app.clearQueue(); clearUntil = nil else clearUntil = imgui.GetTime() + 3 end
        end
        rowEnd(top, height)
        toggle('Automatically play next', app.radio().player, 'advance', 1)
        local music = app.radio().music
        if #music == 0 then emptyState('LIST_UL', 'The queue is empty. Add tracks from the Library.') end
        local deleted, moved
        local rowHeight = scale.f(ROW2)
        local leadWidth = imgui.CalcTextSize(tostring(math.max(99, #music))).x
        beginRows()
        drawList(music, function(i, item)
            imgui.PushIDInt(i)
            local rowTop = imgui.GetCursorPosY()
            dragHandle('music', i, rowTop, rowHeight)
            local active = app.player.kind == 'music' and app.player.item == item
            local playing = active and app.player.state == 'playing'
            local _, double = trackRow(item, rowTop, rowHeight, {selected = active, actions = 1, leadWidth = leadWidth,
                lead = active and fa(playing and 'VOLUME_HIGH' or 'PAUSE') or tostring(i),
                leadColor = active and u32.accent or nil})
            if double then app.play('music', i) end
            moved = dropTarget('music', i) or moved
            if rowIcon(rowTop, rowHeight, 'TRASH', 'remove', 'Remove from queue') then deleted = i end
            rowEnd(rowTop, rowHeight)
            imgui.PopID()
        end, rowHeight)
        imgui.PopStyleVar()
        if deleted then app.remove('music', deleted) elseif moved then app.reorder(unpack(moved)) end
    end
    local function drawFolders()
        app.radio().player.music_player = 4
        style.section('Music folders')
        if actionButton(fa('ARROWS_ROTATE') .. (app.scanning() and '  Scanning...' or '  Sync'), 'sync',
            'Rescan every folder and replace the library with what is found', true) then app.scan(false) end
        imgui.SameLine()
        if actionButton(fa('CODE_MERGE') .. '  Merge', 'merge', 'Rescan and add what is found to the current library') then app.scan(true) end
        imgui.SameLine()
        if actionButton(fa('BROOM') .. '  Clear library', 'clearLibrary', 'Forget discovered tracks; files and the queue are untouched') then app.clearLibrary() end
        local folders = app.radio().folders
        local size = imgui.ImVec2(scale.f(ROW_ICON), scale.f(ROW_ICON))
        imgui.SameLine(imgui.GetWindowContentRegionMax().x - size.x)
        if icon('FOLDER_PLUS', 'addFolder', 'Add folder', size) then folders[#folders + 1] = {folder = '', name = 'New folder'} end
        if #folders == 0 then emptyState('FOLDER_OPEN', 'No folders. Add one, then Sync to find your music.') end
        local height = scale.f(ROW)
        for i, folder in ipairs(folders) do
            imgui.PushIDInt(i)
            local top = imgui.GetCursorPosY()
            local field = top + (height - imgui.GetFrameHeight()) / 2
            imgui.SetCursorPosY(top + (height - imgui.GetTextLineHeight()) / 2)
            imgui.TextColored(colors.muted, '%s', fa('FOLDER'))
            local available = imgui.GetContentRegionAvail().x - imgui.CalcTextSize(fa('FOLDER')).x - trailingWidth(1)
            imgui.SameLine(); imgui.SetCursorPosY(field); edit(folder, 'name', '##name', available * 0.28)
            imgui.SameLine(); imgui.SetCursorPosY(field)
            edit(folder, 'folder', '##path', math.max(scale.f(80), available * 0.72 - imgui.GetStyle().ItemSpacing.x * 2))
            local deleted = rowIcon(top, height, 'TRASH', 'deleteFolder', 'Remove folder (files stay on disk)')
            rowEnd(top, height)
            imgui.PopID()
            if deleted then edits[folder] = nil; table.remove(folders, i); break end
        end
    end
    local outputDevices
    local function drawSettings()
        local radio = app.radio()
        style.section('Playback')
        imgui.TextDisabled('Backend: %s', app.player.backend or 'BASS (opens on playback)')
        local decoders = type(app.decoders) == 'function' and app.decoders() or nil
        if type(decoders) == 'table' and #decoders > 0 then
            imgui.SameLine(); imgui.TextDisabled('%s', '|  Extra formats: ' .. table.concat(decoders, ', '))
            tooltip('BASS add-ons loaded from lib/radio/codecs. MP3, OGG, WAV and AIFF are built into BASS.')
        end
        -- SA-MP's own bass.dll: the version it runs, and the opt-in upgrade
        -- (akacross.bass through radio.lua; the status is cached there).
        local bassInfo = app.bass and app.bass.status()
        if bassInfo then
            local fmt = app.bass.format
            local line = ('Audio library: BASS %s'):format(fmt(bassInfo.loaded) or '?')
            if bassInfo.pending then line = line .. ('  |  BASS %s on the next start'):format(fmt(bassInfo.file)) end
            imgui.TextDisabled('%s', line)
            tooltip(app.bass.text(bassInfo))
            if bassInfo.upgradable and not bassInfo.pending then
                imgui.SameLine()
                if imgui.SmallButton(('Update to %s##bassUpdate'):format(fmt(bassInfo.source))) then
                    local ok, msg = app.bass.update()
                    self:message(msg, ok and 'success' or 'error')
                end
                tooltip('Replaces the game\'s bass.dll for the next start; the old one is kept as bass.dll.bak.')
            end
            if bassInfo.backup then
                imgui.SameLine()
                if imgui.SmallButton(('Restore %s##bassRestore'):format(fmt(bassInfo.backup))) then
                    local ok, msg = app.bass.restore()
                    self:message(msg, ok and 'success' or 'error')
                end
                tooltip('Puts the stock bass.dll back for the next start.')
            end
        end
        outputDevices = outputDevices or (app.outputs and app.outputs() or {})
        local outputName = radio.player.output_device ~= '' and radio.player.output_device or 'Automatic'
        for _, device in ipairs(outputDevices) do
            if device.key == radio.player.output_device then outputName = device.name end
        end
        -- Captions beside framed controls need the frame's text offset to line up.
        imgui.AlignTextToFramePadding(); style.labelled('Audio output')
        imgui.PushItemWidth(math.max(scale.f(100), imgui.GetContentRegionAvail().x - scale.f(80)))
        if imgui.BeginCombo('##audioOutput', app.text(outputName or 'Automatic')) then
            if imgui.Selectable('Automatic', radio.player.output_device == '') then app.selectOutput('') end
            for _, device in ipairs(outputDevices) do
                local label = app.text(device.name) .. (not device.available and ' (unavailable)'
                    or device.follows and ' (follows the system output)' or '')
                if imgui.Selectable(label .. '##output' .. device.id, radio.player.output_device == device.key)
                    and device.available then app.selectOutput(device.key) end
                if not device.available then tooltip('This device is disabled or disconnected.') end
            end
            imgui.EndCombo()
        end
        imgui.PopItemWidth(); style.endLabelled()
        imgui.SameLine(); if imgui.Button('Refresh##outputs') then
            outputDevices = app.outputs()
            if app.bass then app.bass.status(true) end
        end

        toggle('Automatically play next', radio.player, 'advance', 1)
        toggle('Show controls', radio, 'toggle', 2)
        if toggle('Background play', radio.player, 'background_play', 1) then app.backgroundPlay() end
        tooltip('Keep playing and advance tracks while the game is unfocused.')
        toggle('Announce tracks', radio.player, 'announce', 2)
        if toggle('NoRadio', radio, 'noradio', 1) then app.toggleGameRadio(radio.noradio) end
        imgui.AlignTextToFramePadding(); style.labelled('Volume')
        volumeControl('settingsVolume', imgui.GetContentRegionAvail().x, imgui.GetFrameHeight()); style.endLabelled()
        style.section('Preferences')
        bindSet:render()
    end
    local historyOpts = {actions = 1}
    local function makeHistoryRow(entry)
        return {title = app.text(entry.title), lead = os.date('%H:%M:%S', entry.time)}
    end
    local function drawHistory()
        style.section('Recently played')
        local recent = app.player.recent
        if #recent == 0 then emptyState('CLOCK_ROTATE_LEFT', 'Song titles appear here as stations send them.') end
        local height, leadWidth = scale.f(ROW), imgui.CalcTextSize('00:00:00').x
        beginRows()
        for i, entry in ipairs(recent) do
            imgui.PushIDInt(i)
            local top = imgui.GetCursorPosY()
            local row = cachedRow(entry, makeHistoryRow)
            historyOpts.title, historyOpts.lead, historyOpts.leadWidth = row.title, row.lead, leadWidth
            rowLabel(top, height, historyOpts, true)
            if rowIcon(top, height, 'COPY', 'copy', 'Copy track title') then imgui.SetClipboardText(entry.title) end
            rowEnd(top, height)
            imgui.PopID()
        end
        imgui.PopStyleVar()
    end
    local hudScaleRow = {
        label = 'Player scale', id = 'RadioHudScale', cdata = prefs.hudScale, min = 0.5, max = 2.5,
        -- geometry follows the drag; its font is re-baked once, when the drag ends
        onCommit = function() uiApp:requestScale() end,
        tooltip = 'Size of the on-screen player only. Independent of the UI scale above.',
    }
    local CONTROL_PLACES = {'below', 'above'}
    local CONTROL_LABELS = {below = 'Below the title', above = 'Above the title'}
    local setControls   -- below: moves the anchor so the player stays where it is
    local interfaceOptions = {
        uiScale = prefs.uiScale, onApply = function() uiApp:requestScale() end,
        scaleTooltip = 'Size of Radio\'s settings window, on top of the automatic resolution scaling.\n'
            .. 'The on-screen player has its own scale below.',
        overlays = {hudScaleRow},
        factors = {{label = 'Menu', value = scale.get}, {label = 'Player', value = hudFactor}},
        notes = {'The UI scale sizes this window; the player scale sizes the on-screen player.'},
        extras = function()
            updateUiM.section(release)
            style.section('Accent color')
            local accent = prefs.accent
            accentBuffer[0], accentBuffer[1], accentBuffer[2] = accent.x, accent.y, accent.z
            imgui.AlignTextToFramePadding(); imgui.Text('Accent')
            imgui.SameLine(scale.f(style.LABEL_W or 150))
            if imgui.ColorEdit3('##radioAccent', accentBuffer, imgui.ColorEditFlags.NoInputs + imgui.ColorEditFlags.NoLabel) then
                accent.x, accent.y, accent.z = accentBuffer[0], accentBuffer[1], accentBuffer[2]
                themeDirty = true
            end
            tooltip('The colour Radio\'s window, player controls and HUD are built from. Save keeps it.')
            local d = defaultAccent
            if math.abs(accent.x - d[1]) + math.abs(accent.y - d[2]) + math.abs(accent.z - d[3]) > 0.002 then
                imgui.SameLine()
                if icon('ROTATE_LEFT', 'accentReset', 'Reset to the default accent') then
                    accent.x, accent.y, accent.z = d[1], d[2], d[3]; themeDirty = true
                end
            end
            style.section('Player')
            imgui.AlignTextToFramePadding(); imgui.Text('Controls')
            imgui.SameLine(scale.f(style.LABEL_W or 150))
            for i, place in ipairs(CONTROL_PLACES) do
                if i > 1 then imgui.SameLine() end
                if imgui.RadioButtonBool(CONTROL_LABELS[place] .. '##radioControls', prefs.hudControls == place) then
                    setControls(place)
                end
            end
            tooltip('Where the play and volume controls appear on the on-screen player. Above: the player grows upward, for a player near the bottom of the screen.')
            style.toggle('Match refresh rate', 'radioMatchRefresh', prefs.matchRefresh, 1)
            tooltip('Redraw the player, and this window while it sits open, at your monitor\'s refresh rate instead of 30 times a second: the scrolling title and the progress bar move smoothly on a 120 or 144 Hz screen, for a little frame time. No difference on a 60 Hz screen.')
            imgui.TextDisabled('Move and resize the player with Edit layout, under Layout above.')
        end,
    }
    local tabs = {
        {id = 'now', label = 'Now Playing', draw = drawHistory},
        {id = 'stations', label = 'Stations', draw = drawStations},
        {id = 'library', label = 'Library', draw = drawLibrary},
        {id = 'queue', label = 'Queue', draw = drawQueue},
        {id = 'folders', label = 'Folders', draw = drawFolders},
        {id = 'settings', label = 'Settings', draw = drawSettings},
        {id = 'interface', label = 'Interface', draw = function()
            -- a config load replaces the cdata: hand the tab the live ones
            interfaceOptions.uiScale, hudScaleRow.cdata = prefs.uiScale, prefs.hudScale
            interface.render(interfaceOptions)
        end},
    }
    local function resync()
        local factor = tonumber(prefs.uiScale[0])
        prefs.uiScale[0] = factor == factor and math.max(0.5, math.min(2, factor)) or 1
        interface.resync(prefs.uiScale)
        edits, editing, draggingSeek = {}, {}, false
        for i, tab in ipairs(tabs) do tab.flags = i == app.radio().player.music_player + 1 and 2 or 0 end
        if prefs.hudControls ~= 'above' then prefs.hudControls = 'below' end
        hudPivot.y = prefs.hudControls == 'above' and 1 or 0
        hudPos.x, hudPos.y = app.radio().imgui.pos[1], app.radio().imgui.pos[2]
        if windows then windows:get(settingsName).pos = prefs.position end
        if uiApp then uiApp:requestScale() end
    end
    function self:resync() resync() end
    function self:reload() cfg:load('interface'); resync() end
    function self:reset() cfg:reset('interface'); resync() end
    function self:save() cfg:save('interface') end
    function self:toggle() menu[0] = not menu[0] end
    function self:message(message, kind) notifications.Notification('Radio', app.text(message), kind or 'info', 5) end
    function self:shutdown()
        terminating, menu[0] = true, false
        for identity in pairs(artworkTexture) do artworkLoader:release(identity) end
        consumeArtwork(displayedArtwork)
        displayedArtwork, artworkPath = nil, nil
        cursor.shutdown()
    end
    function self:onWindowMessage(message, key, extra)
        return window.escapeKey(message, key, extra)
    end
    -- The UI half every mod shares (akacross.app): boot and re-bake order, the shared
    -- title bar, the frame and its cursor/layer wiring. Radio's theme is the user's
    -- accent; its faces are its own (buildFonts).
    uiApp = appM.new{
        imgui = imgui, scale = scale, style = style, window = window, cursor = cursor,
        notification = notifications, fontAtlas = fonts,
        name = 'Radio', label = 'Radio',
        alive = function() return not terminating end,
        active = function() return app.ready() end,
        applyStyle = function() applyTheme(); themeDirty = false end,
        uiScale = function() return prefs.uiScale end,   -- a config load replaces the cdata
        screenRes = screen, mousePos = mouse,
        fonts = {
            paths = {getFolderPath(0x14) .. '/trebucbd.ttf', getWorkingDirectory() .. '/resource/fonts/SamsungSans-Regular.ttf'},
            build = buildFonts,
        },
        onInit = function() initialized = true end,
    }
    windows = uiApp.windows
    local card = {title = function() return 'Radio' end, right = function() return 'v' .. app.version end,
        status = function() return #app.radio().stations .. ' stations  /  ' .. #app.radio().music .. ' queued' end}
    windows:add(settingsName, {
        -- the now-playing marquee and progress keep moving while the menu sits
        -- open: 30 Hz, or the monitor's rate with Match refresh rate on
        idle = movingHz,
        open = menu, pos = prefs.position, pivot = imgui.ImVec2(0.5, 0.5), size = imgui.ImVec2(0, 0),
        flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
        borderSize = new.float(1), dragging = new.bool(true), titlebarHeight = new.int(30),
        overlay = new.bool(false), role = window.ROLE_WINDOW, allowCursor = new.bool(true),
        conditions = function() return app.ready() and not isPauseMenuActive() end,
        sizer = function(size) size.x, size.y = scale.i(780), scale.i(720); scale.clampToScreen(size, 0.92) end,
        draw = function()
            style.card(card); updateUiM.banner(release); nowPlaying()
            style.tabBodies('##radioTabs', '##radioBody_', tabs, style.tabBodySize)
            for _, tab in ipairs(tabs) do tab.flags = 0 end
            imgui.Separator()
            if actionButton(fa('FLOPPY_DISK') .. '  Save', 'Save', 'Save now. Changes also save on their own a moment after you make them.', true)
                and app.save() then self:message('Settings saved.', 'success') end
            imgui.SameLine()
            if actionButton(fa('ROTATE_LEFT') .. '  Reload', 'Reload settings', 'Discard unsaved changes and reload from disk') then app.reload() end
            imgui.SameLine()
            if actionButton('Reset to defaults', 'Reset to defaults', 'Restore every Radio setting to its default') then app.reset() end
            imgui.SameLine(imgui.GetWindowContentRegionMax().x - imgui.CalcTextSize('Close').x - imgui.GetStyle().FramePadding.x * 2)
            if actionButton('Close', 'Close') then menu[0] = false end
        end,
    })
    -- The player's spacing at its own size: the shared theme's design values
    -- (style.apply) times the player's factor, pushed around its window.
    local hudPadding, hudFrame, hudSpacing, hudInner = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0), imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
    local hudGrip = fa('GRIP_VERTICAL')
    --[[
        The controls (transport, volume) go below the now-playing lines or above
        them. Above, the player is anchored at its BOTTOM-left corner (pivot y 1),
        so it grows upward as they appear and the title stays where it is - for a
        player near the bottom of the screen. Switching moves the stored anchor to
        the other corner of the box as it is drawn, so the player does not jump.
    ]]
    setControls = function(place)
        if place == prefs.hudControls then return end
        local hud = windows and windows:get(hudName)
        local height = hud and hud.measured and hud.measured.y or 0
        hudPos.y = hudPos.y + (place == 'above' and height or -height)
        prefs.hudControls = place
        hudPivot.y = place == 'above' and 1 or 0
        app.radio().imgui.pos[1], app.radio().imgui.pos[2] = hudPos.x, hudPos.y
    end
    local function hudControls(full)
        transport(true)
        -- Keep the volume row while the HUD is hovered or one of its controls is
        -- held. Plain IsWindowHovered turns false the moment an item is pressed,
        -- which hid the slider mid-drag and swallowed the mute click; the short
        -- grace covers the frame where the window grows under the pointer.
        local now = imgui.GetTime()
        if imgui.IsWindowHovered(imgui.HoveredFlags.RootAndChildWindows
            + imgui.HoveredFlags.AllowWhenBlockedByActiveItem) then
            hudVolumeUntil = now + 0.6
        end
        if now < hudVolumeUntil then
            local height = unit(22)
            volumeControl('hudVolume', full - height - unit(2) - imgui.GetStyle().ItemSpacing.x, height)
            if imgui.IsItemActive() then hudVolumeUntil = now + 0.6 end
        end
    end
    -- The sample lines the player shows while it is being placed (the menu
    -- open or the layout edited) with nothing loaded. The state glyph and the
    -- controls stay the player's own: they still do what they say.
    local HUD_SAMPLE = {title = 'Station name', who = 'Artist - Song title'}
    local function drawHud()
        local p = app.player
        local metadata = p.metadata or {}
        local editing = window.editing()
        local interactive = menu[0] or sampIsChatInputActive() or editing
        local sample = (menu[0] or editing) and not p.item
        local above = interactive and prefs.hudControls == 'above'
        -- Two short lines: the source glyph and title, then the state, LIVE and who.
        local width, line = unit(220), imgui.GetTextLineHeight()
        -- the row width before the row exists (controls above): glyph(s) + title
        local gap = imgui.GetStyle().ItemSpacing.x
        local full = width + imgui.CalcTextSize(fa('RADIO')).x + gap + (editing and imgui.CalcTextSize(hudGrip).x + gap or 0)
        if above then hudControls(full) end
        local left = imgui.GetCursorScreenPos().x
        -- While the layout is being edited the player can be dragged: say so.
        if editing then imgui.TextColored(colors.muted, '%s', hudGrip); imgui.SameLine() end
        imgui.TextColored(colors.accent, '%s', fa(p.kind == 'radio' and 'RADIO' or 'MUSIC')); imgui.SameLine()
        marquee('##marquee', sample and HUD_SAMPLE.title or app.text(metadata.title or 'Radio'), width, line)
        full = imgui.GetItemRectMax().x - left
        local glyph = p.state == 'playing' and 'PLAY' or p.state == 'paused' and 'PAUSE'
            or p.state == 'failed' and 'CIRCLE_EXCLAMATION' or p.state == 'loading' and 'ELLIPSIS' or 'STOP'
        local who = sample and HUD_SAMPLE.who
            or metadata.artist ~= nil and metadata.artist ~= '' and metadata.artist
            or p.kind == 'radio' and p.item and p.item.name or stateLabels[p.state] or ''
        imgui.TextColored(colors[p.state] or colors.stopped, '%s', fa(glyph))
        if p.kind == 'radio' and (p.state == 'playing' or p.state == 'paused') then
            imgui.SameLine(); imgui.TextColored(colors.live, '%s', 'LIVE')
        end
        imgui.SameLine()
        imgui.PushStyleColor(imgui.Col.Text, colors.muted)
        marquee('##who', app.text(who), math.max(unit(40), left + full - imgui.GetCursorScreenPos().x), line)
        imgui.PopStyleColor()
        if p.seekable then
            local dl, origin = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
            local thick = unit(3)
            imgui.Dummy(imgui.ImVec2(full, thick))
            local ratio = p.duration > 0 and math.max(0, math.min(1, p.elapsed / p.duration)) or 0
            fill(dl, origin.x, origin.y, origin.x + full, origin.y + thick, u32.track, thick / 2)
            fill(dl, origin.x, origin.y, origin.x + full * ratio, origin.y + thick, u32.accent, thick / 2)
        end
        if interactive and not above then hudControls(full) end
        if editing and imgui.IsWindowHovered() and not imgui.IsAnyItemHovered() then
            imgui.SetTooltip('Drag to move, scroll to resize')
        end
    end
    windows:add(hudName, {
        refresh = movingHz,   -- marquee and pulse at 30 Hz (or the monitor's rate); held in between
        open = hudOpen, pos = hudPos, pivot = hudPivot, size = imgui.ImVec2(0, 0),
        flags = window.OVERLAY_FLAGS + imgui.WindowFlags.AlwaysAutoResize,
        role = window.ROLE_WINDOW, layer = window.LAYER_OVERLAY, overlay = new.bool(true),
        -- Moved and resized while the layout is edited (Interface tab: Edit
        -- layout, Edit all mods, or /layout), from anywhere on the player that
        -- is not a control; the wheel sets the Player scale. -1: the whole
        -- window is the grip.
        allowCursor = new.bool(false), titlebarHeight = new.int(-1),
        movable = true, label = 'Player',
        resize = {get = function() return prefs.hudScale end, min = 0.5, max = 2.5,
            onCommit = function() uiApp:requestScale() end},
        -- Shown while it is placed (the menu open or the layout edited) even
        -- with Show controls off, with sample lines when nothing is loaded.
        conditions = function()
            return app.ready() and (app.radio().toggle or menu[0] or window.editing())
                and not isPauseMenuActive()
                and not sampIsScoreboardOpen() and sampGetChatDisplayMode() > 0 and not isKeyDown(VK_F10)
        end,
        style = function(p)
            hudPadding.x, hudPadding.y = hudUnit(12), hudUnit(9)
            hudFrame.x, hudFrame.y = hudUnit(8), hudUnit(4)
            hudSpacing.x, hudSpacing.y = hudUnit(9), hudUnit(7)
            hudInner.x, hudInner.y = hudUnit(7), hudUnit(5)
            p:color(imgui.Col.WindowBg, hudFill)
            p:varFloat(imgui.StyleVar.WindowRounding, hudUnit(10))
            p:varVec2(imgui.StyleVar.WindowPadding, hudPadding)
            p:varVec2(imgui.StyleVar.FramePadding, hudFrame)
            p:varVec2(imgui.StyleVar.ItemSpacing, hudSpacing)
            p:varVec2(imgui.StyleVar.ItemInnerSpacing, hudInner)
            p:varFloat(imgui.StyleVar.FrameRounding, hudUnit(4))
            p:varFloat(imgui.StyleVar.GrabMinSize, hudUnit(11))
            p:varFloat(imgui.StyleVar.GrabRounding, hudUnit(4))
        end,
        draw = function()
            -- the shared helpers size themselves by the player's factor here
            unit = hudUnit
            if hudFont then imgui.PushFont(hudFont) end
            local ok, err = pcall(drawHud)
            if hudFont then imgui.PopFont() end
            unit = scale.f
            if not ok then error(err, 0) end
        end,
    })
    resync()
    updateUiM.attach(release, uiApp)
    uiApp:start{
        beforeFrame = function()
            local sw, sh = getScreenResolution()
            if sw ~= screen.x or sh ~= screen.y then screen.x, screen.y = sw, sh; uiApp:requestScale() end
            if themeDirty then themeDirty = false; applyTheme() end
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
            local interactive = menu[0] or sampIsChatInputActive() or window.editing()
            hud.flags = window.OVERLAY_FLAGS + imgui.WindowFlags.AlwaysAutoResize + (interactive and 0 or imgui.WindowFlags.NoMouseInputs)
        end,
        afterModals = function()
            app.radio().imgui.pos[1], app.radio().imgui.pos[2] = hudPos.x, hudPos.y
        end,
    }
    return self
end
M._VERSION = '2.2.1'  -- versioned from radio 2.2.1, for the release manifest
return M
