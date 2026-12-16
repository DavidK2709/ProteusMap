--- Small helpers without engine access: logging, paths, data files and the persistent state file.
---@class proteus.util
local M = {}

---@alias LogLevel "Off"|"Error"|"Warning"|"Info"|"Verbose"

local LEVELS = { Off = 0, Error = 1, Warning = 2, Info = 3, Verbose = 4 }
local threshold = LEVELS.Info
local scriptsDir = "."

--- Sets the Scripts folder all relative paths start from, and the log threshold.
---@param scriptsPath string Absolute path of the mod's Scripts folder.
---@param logLevel LogLevel|nil Messages above this level are dropped; unknown values mean "Info".
function M.init(scriptsPath, logLevel)
    scriptsDir = scriptsPath
    threshold = LEVELS[logLevel] or LEVELS.Info
end

--- Writes one line to the UE4SS console and log, prefixed with the mod name and the level.
---@param level LogLevel
---@param fmt string Format string for `string.format`.
---@param ... any Format arguments.
function M.log(level, fmt, ...)
    if (LEVELS[level] or LEVELS.Info) > threshold then return end
    print(string.format("[ProteusMap][%s] " .. fmt .. "\n", level, ...))
end

---@param value number
---@param lo number
---@param hi number
---@return number clamped `value` limited to `[lo, hi]`.
function M.clamp(value, lo, hi)
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

--- Turns a path relative to the Scripts folder into an absolute Windows path.
---@param relative string Path with forward slashes, e.g. `"assets/pixel.png"`.
---@return string
function M.path(relative)
    return scriptsDir .. "\\" .. relative:gsub("/", "\\")
end

--- Runs a Lua data file that returns a table (generated map and catalog data).
---@param relative string Path relative to the Scripts folder.
---@return table|nil data The returned table, or nil (logged) if the file is missing or fails.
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

--- Path of a file next to the game's own saves (`%LOCALAPPDATA%\Subnautica2\Saved`).
--- A mod update never resets files there, and the game folder does not need to be writable.
---@param name string File name.
---@return string|nil path nil when `LOCALAPPDATA` is not set.
function M.savedPath(name)
    local base = os.getenv("LOCALAPPDATA")
    if not base then return nil end
    return base .. "\\Subnautica2\\Saved\\" .. name
end

---@return string|nil
local function stateFile()
    return M.savedPath("ProteusMap.cfg")
end

--- Reads the persistent state file (`key=value` lines).
---@return table<string, string> state Empty when the file does not exist yet.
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

--- Writes the persistent state file, keys sorted so the file stays diff-friendly.
---@param state table<string, any> Values are written with `tostring`.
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
