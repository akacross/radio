-- SPDX-License-Identifier: GPL-3.0-only
-- A separate lane reads local tags without opening playback channels on the game thread.
local M = {}
local core = require 'radio.core'
local function libFile(rel)
    local ok, p = pcall(require, 'akacross.platform')
    local LIB = ok and type(p) == 'table' and p.LIB or 'lib'
    return getWorkingDirectory() .. '\\' .. LIB .. '\\' .. rel
end
local function readFiles(linda, paths, dll, plugin)
    local audio = require('radio.audio').new{dll = dll, pluginPath = plugin, workerFactory = false, log = function() end}
    set_finalizer(function() audio:shutdown() end)
    local batch = {}
    for i, file in ipairs(paths) do
        if linda:get('cancel') then return end
        local data, err = audio:inspect(file)
        batch[#batch + 1] = {file = file, data = data or {}, error = err}
        if #batch == 16 or i == #paths then
            linda:send('batch', batch); batch = {}
            linda:set('completed', i)
        end
    end
    linda:set('done', true)
end
function M.new()
    local self = {records = {}, revision = 0, completed = 0, total = 0, retired = {}}
    function self:cancel()
        if self.job then
            self.job.linda:set('cancel', true)
            self.retired[#self.retired + 1] = self.job
            self.job = nil
        end
    end
    function self:start(items)
        self:cancel()
        local paths, seen = {}, {}
        for _, item in ipairs(items) do
            local key = core.pathKey(item.file)
            if not seen[key] and not core.isRemote(item.file) then
                seen[key] = true; paths[#paths + 1] = item.file
            end
        end
        self.completed, self.total, self.error = 0, #paths, nil
        if #paths == 0 then return end
        local ok, job = pcall(function()
            local lanes = require 'lanes'
            if lanes.configure then lanes = lanes.configure() end
            local linda = lanes.linda()
            local generate = lanes.gen('*', {cancelstep = false, package = {path = package.path, cpath = package.cpath}}, readFiles)
            return {linda = linda, lane = generate(linda, paths, getGameDirectory() .. '\\bass.dll',
                libFile('radio\\codecs\\bassflac.dll'))}
        end)
        if ok then self.job = job else self.error = 'Tag indexing unavailable: ' .. tostring(job) end
    end
    function self:pump()
        for i = #self.retired, 1, -1 do
            local status = self.retired[i].lane.status
            if status == 'done' or status == 'error' or status == 'cancelled' then table.remove(self.retired, i) end
        end
        if not self.job then return false end
        local changed, linda = false, self.job.linda
        -- Bound the work adopted on each game tick, even for a large collection.
        for _ = 1, 4 do
            local _, batch = linda:receive(0, 'batch')
            if not batch then break end
            for _, entry in ipairs(batch) do self.records[core.pathKey(entry.file)] = entry.data end
            self.completed, changed = self.completed + #batch, true
        end
        if changed then self.revision = self.revision + 1 end
        local status = self.job.lane.status
        if self.completed == self.total then self.job = nil
        elseif status == 'error' or status == 'cancelled' then
            self.error = 'Some tags could not be indexed. Rescan to retry.'; self.job = nil
        end
        return changed
    end
    return self
end
M._VERSION = '2.2.1'  -- versioned from radio 2.2.1, for the release manifest
return M
