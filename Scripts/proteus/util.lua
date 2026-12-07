local M = {}

local LEVELS = { Off = 0, Error = 1, Warning = 2, Info = 3, Verbose = 4 }
local threshold = LEVELS.Info
local scriptsDir = "."

function M.init(scriptsPath, logLevel)
    scriptsDir = scriptsPath
    threshold = LEVELS[logLevel] or LEVELS.Info
end

function M.log(level, fmt, ...)
    if (LEVELS[level] or LEVELS.Info) > threshold then return end
    print(string.format("[ProteusMap][%s] " .. fmt .. "\n", level, ...))
end

function M.clamp(value, lo, hi)
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

function M.path(relative)
    return scriptsDir .. "\\" .. relative:gsub("/", "\\")
end

function M.loadTable(relative)
    local chunk, err = loadfile(M.path(relative))
    if not chunk then
        M.log("Error", "cannot load %s: %s", relative, tostring(err))
        return nil
    end
    local ok, result = pcall(chunk)
    if not ok then
        M.log("Error", "cannot run %s: %s", relative, tostring(result))
        return nil
    end
    return result
end

-- Persistent files live next to the game's own saves, so a mod update never resets them
-- and the game folder does not need to be writable.
function M.savedPath(name)
    local base = os.getenv("LOCALAPPDATA")
    if not base then return nil end
    return base .. "\\Subnautica2\\Saved\\" .. name
end

local function stateFile()
    return M.savedPath("ProteusMap.cfg")
end

function M.readState()
    local state = {}
    local file = stateFile() and io.open(stateFile(), "r")
    if not file then return state end
    for line in file:lines() do
        local key, value = line:match("^%s*([%w%._]+)%s*=%s*(.-)%s*$")
        if key then state[key] = value end
    end
    file:close()
    return state
end

function M.writeState(state)
    local file = stateFile() and io.open(stateFile(), "w")
    if not file then
        M.log("Warning", "cannot write state file")
        return
    end
    local keys = {}
    for key in pairs(state) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        file:write(key, "=", tostring(state[key]), "\n")
    end
    file:close()
end

return M
