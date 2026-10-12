-- SPDX-License-Identifier: GPL-3.0-only
local M = {MAX_IMAGE_BYTES = 5 * 1024 * 1024, MAX_SCAN_BYTES = 8 * 1024 * 1024}
local MAX_DIMENSION, MAX_PIXELS = 4096, 12000000

local function be(data, at, count)
    if at < 1 or at + count - 1 > #data then return nil end
    local value = 0
    for i = at, at + count - 1 do value = value * 256 + data:byte(i) end
    return value
end

local function syncsafe(data, at)
    local a, b, c, d = data:byte(at, at + 3)
    if not d or a >= 128 or b >= 128 or c >= 128 or d >= 128 then return nil end
    return ((a * 128 + b) * 128 + c) * 128 + d
end

function M.imageInfo(data)
    if type(data) ~= 'string' or #data == 0 or #data > M.MAX_IMAGE_BYTES then return nil end
    local width, height, format
    if data:sub(1, 8) == '\137PNG\r\n\26\n' and data:sub(13, 16) == 'IHDR' then
        width, height, format = be(data, 17, 4), be(data, 21, 4), 'png'
    elseif data:sub(1, 2) == '\255\216' then
        local pos = 3
        while pos + 3 <= #data do
            if data:byte(pos) ~= 255 then pos = pos + 1
            else
                while data:byte(pos) == 255 do pos = pos + 1 end
                local marker = data:byte(pos)
                pos = pos + 1
                -- Fill bytes may run to the end of a truncated image.
                if not marker or marker == 217 or marker == 218 then break end
                if marker ~= 0 and marker ~= 1 and not (marker >= 208 and marker <= 215) then
                    local length = be(data, pos, 2)
                    if not length or length < 2 or pos + length - 1 > #data then break end
                    if (marker >= 192 and marker <= 195) or (marker >= 197 and marker <= 199)
                        or (marker >= 201 and marker <= 203) or (marker >= 205 and marker <= 207) then
                        height, width, format = be(data, pos + 3, 2), be(data, pos + 5, 2), 'jpg'
                        break
                    end
                    pos = pos + length
                end
            end
        end
    end
    if not width or not height or width < 1 or height < 1 or width > MAX_DIMENSION or height > MAX_DIMENSION
        or width * height > MAX_PIXELS then return nil end
    return {width = width, height = height, format = format}
end

local function id3Picture(data)
    if data:sub(1, 3) ~= 'ID3' or #data < 10 then return nil end
    local version, flags = data:byte(4), data:byte(6)
    if version < 3 or version > 4 then return nil end
    local length = syncsafe(data, 7)
    if not length or length > M.MAX_SCAN_BYTES - 10 then return nil end
    local body = data:sub(11, 10 + length)
    if flags % 64 >= 32 then
        if #body < 4 then return nil end
        local extension = version == 4 and syncsafe(body, 1) or be(body, 1, 4)
        if not extension then return nil end
        body = body:sub(extension + (version == 4 and 1 or 5))
    end
    local pos, best, front = 1, nil, nil
    while pos + 9 <= #body do
        local name = body:sub(pos, pos + 3)
        if not name:match('^[A-Z0-9]+$') then break end
        local size = version == 4 and syncsafe(body, pos + 4) or be(body, pos + 4, 4)
        if not size or size < 1 or pos + 10 + size - 1 > #body then break end
        local frameFlags = be(body, pos + 8, 2) or 0
        if name == 'APIC' and frameFlags < 128 then
            local payload = body:sub(pos + 10, pos + 9 + size)
            local encoding = payload:byte(1)
            local mimeEnd = payload:find('\0', 2, true)
            if mimeEnd then
                local pictureType = payload:byte(mimeEnd + 1)
                local description = mimeEnd + 2
                local imageStart
                if encoding == 1 or encoding == 2 then
                    local i = description
                    while i < #payload do
                        if payload:byte(i) == 0 and payload:byte(i + 1) == 0 then imageStart = i + 2; break end
                        i = i + 2
                    end
                else
                    local endAt = payload:find('\0', description, true)
                    if endAt then imageStart = endAt + 1 end
                end
                if imageStart and imageStart <= #payload then
                    local image = payload:sub(imageStart)
                    if M.imageInfo(image) then
                        if pictureType == 3 then front = image; break end
                        best = best or image
                    end
                end
            end
        end
        pos = pos + 10 + size
    end
    return front or best
end

local function flacPicture(data)
    local offset = 1
    if data:sub(1, 3) == 'ID3' then
        local length = syncsafe(data, 7)
        if not length then return nil end
        offset = 11 + length
    end
    if data:sub(offset, offset + 3) ~= 'fLaC' then return nil end
    local pos, best, front = offset + 4, nil, nil
    while pos + 3 <= #data do
        local header, size = data:byte(pos), be(data, pos + 1, 3)
        if not size or pos + 4 + size - 1 > #data then break end
        if header % 128 == 6 then
            local block = data:sub(pos + 4, pos + 3 + size)
            local kind, mimeLength = be(block, 1, 4), be(block, 5, 4)
            if kind and mimeLength and mimeLength <= 128 then
                local at = 9 + mimeLength
                local descriptionLength = be(block, at, 4)
                if descriptionLength and descriptionLength <= 4096 then
                    at = at + 4 + descriptionLength
                    local width, height = be(block, at, 4), be(block, at + 4, 4)
                    local depth, colors, imageLength = be(block, at + 8, 4), be(block, at + 12, 4), be(block, at + 16, 4)
                    at = at + 20
                    if width and height and depth and colors and imageLength and imageLength <= M.MAX_IMAGE_BYTES
                        and at + imageLength - 1 <= #block then
                        local image = block:sub(at, at + imageLength - 1)
                        local info = M.imageInfo(image)
                        -- Some taggers leave picture dimensions unset; validate the image header itself.
                        if info then
                            if kind == 3 then front = image; break end
                            best = best or image
                        end
                    end
                end
            end
        end
        pos = pos + 4 + size
        if header >= 128 then break end
    end
    return front or best
end

function M.embedded(data)
    if type(data) ~= 'string' or #data > M.MAX_SCAN_BYTES then return nil end
    return id3Picture(data) or flacPicture(data)
end

function M.readImage(path)
    local file = io.open(path, 'rb')
    if not file then return nil end
    local data = file:read(M.MAX_IMAGE_BYTES + 1)
    file:close()
    if not data or #data > M.MAX_IMAGE_BYTES or not M.imageInfo(data) then return nil end
    return data
end

function M.readLocal(path)
    local file = io.open(path, 'rb')
    if file then
        local data = file:read(M.MAX_SCAN_BYTES)
        file:close()
        if data and #data > 0 then
            local image = M.embedded(data)
            if image then return image, 'embedded:' .. path end
        end
    end
    local folder = path:match('^(.*[/\\])') or ''
    for _, name in ipairs({'cover.jpg', 'cover.jpeg', 'cover.png', 'folder.jpg', 'folder.jpeg', 'folder.png',
        'front.jpg', 'front.jpeg', 'front.png', 'covers/front.jpg', 'Covers/Front.jpg', 'scans/Front.jpg'}) do
        local candidate = folder .. name
        local image = M.readImage(candidate)
        if image then return image, 'file:' .. candidate end
    end
    -- Scene releases often use an album-named 00-*.jpg instead of cover.jpg.
    local candidates = {}
    pcall(function()
        local lfs = require 'lfs'
        local iterator, directory = lfs.dir(folder ~= '' and folder or '.')
        local count = 0
        for name in iterator, directory do
            count = count + 1
            if count > 256 then if directory.close then directory:close() end; break end
            local lower = name:lower()
            if (lower:match('%.jpe?g$') or lower:match('%.png$'))
                and not lower:find('back', 1, true) and not lower:find('disc', 1, true) then
                candidates[#candidates + 1] = name
            end
        end
    end)
    table.sort(candidates, function(a, b) return a:lower() < b:lower() end)
    for i = 1, math.min(#candidates, 16) do
        local candidate = folder .. candidates[i]
        local image = M.readImage(candidate)
        if image then return image, 'file:' .. candidate end
    end
end

local function resolveWorker(linda, path, destination, embedded)
    local artwork = require 'radio.artwork'
    if linda:get('cancel') then return end
    local ok, result, identity = pcall(function()
        if embedded then return artwork.readLocal(path) end
        local image = artwork.readImage(path)
        return image, image and ('file:' .. path) or nil
    end)
    if not ok or not result then linda:send('result', {error = ok and 'No valid artwork found.' or tostring(result)}); return end
    local info = artwork.imageInfo(result)
    if identity:sub(1, 9) == 'embedded:' then
        if linda:get('cancel') then return end
        local file = io.open(destination .. '.tmp', 'wb')
        if not file then linda:send('result', {error = 'Cannot write artwork cache.'}); return end
        local wrote, err = file:write(result)
        local closed, closeErr = file:close()
        if not wrote or not closed then
            os.remove(destination .. '.tmp')
            linda:send('result', {error = tostring(err or closeErr)}); return
        end
        if linda:get('cancel') then os.remove(destination .. '.tmp'); return end
        local renamed, renameErr = os.rename(destination .. '.tmp', destination)
        if not renamed then os.remove(destination .. '.tmp'); linda:send('result', {error = tostring(renameErr)}); return end
        result = destination
    else
        result = identity:sub(6)
    end
    if linda:get('cancel') then
        if identity:sub(1, 9) == 'embedded:' then os.remove(destination); os.remove(destination .. '.tmp') end
        return
    end
    linda:send('result', {path = result, identity = identity, width = info.width, height = info.height})
end

function M.resolver(opts)
    opts = opts or {}
    local self = {sequence = 0, retired = {}, result = nil, job = nil, cache = opts.cache}
    local function retire(job)
        if not job then return end
        job.linda:set('cancel', true)
        self.retired[#self.retired + 1] = job
    end
    function self:request(path, generation, embedded)
        retire(self.job)
        self.job, self.result = nil, nil
        if type(path) ~= 'string' or path == '' then return false end
        self.sequence = self.sequence + 1
        local cache = self.cache or (getWorkingDirectory() .. '\\resource\\audio\\radio\\artwork')
        if createDirectory then pcall(createDirectory, cache) end
        local destination = cache .. '\\cover-' .. tostring(os.time()) .. '-' .. self.sequence .. '.img'
        local ok, job = pcall(function()
            local lanes = require 'lanes'
            if lanes.configure then lanes = lanes.configure() end
            local linda = lanes.linda()
            local generate = lanes.gen('*', {cancelstep = false, package = {path = package.path, cpath = package.cpath}}, resolveWorker)
            return {linda = linda, lane = generate(linda, path, destination, embedded == true), generation = generation,
                destination = destination}
        end)
        if not ok then self.result = {generation = generation, error = tostring(job)}; return false end
        self.job = job
        return true
    end
    function self:pump(generation)
        for i = #self.retired, 1, -1 do
            local job = self.retired[i]
            local status = job.lane.status
            if status == 'done' or status == 'error' or status == 'cancelled' then
                os.remove(job.destination); os.remove(job.destination .. '.tmp')
                table.remove(self.retired, i)
            end
        end
        local job = self.job
        if not job then
            if self.result and self.result.generation ~= generation then self.result = nil end
            return self.result
        end
        if job.generation ~= generation then
            retire(job); self.job = nil
            return nil
        end
        local _, result = job.linda:receive(0, 'result')
        local status = job.lane.status
        if result then
            self.job = nil
            result.generation = job.generation
            if not result.path then os.remove(job.destination) end
            self.result = result
        elseif status == 'error' or status == 'cancelled' then
            self.job = nil; os.remove(job.destination); os.remove(job.destination .. '.tmp')
            self.result = {generation = job.generation, error = 'Artwork worker failed.'}
        end
        return self.result
    end
    function self:cancel()
        retire(self.job); self.job = nil
        if self.result and self.result.path and self.result.identity and self.result.identity:sub(1, 9) == 'embedded:' then
            os.remove(self.result.path)
        end
        self.result = nil
    end
    return self
end

M._VERSION = '2.2.1'  -- versioned from radio 2.2.1, for the release manifest
return M