local M = {}

local dap = require('dap')
local cli = require('devcontainers.cli')
local log = require('devcontainers.log').dap
local path_mappers = require('devcontainers.path_mappers')

local listeners_installed = false

---@class devcontainers.dap.Mappers
---@field plain devcontainers.path_mappers.Mappers
---@field uri devcontainers.path_mappers.Mappers

---@param workspace_dir string
---@return devcontainers.dap.Mappers
local function make_mappers(workspace_dir)
    return {
        plain = path_mappers.make_plain(workspace_dir),
        uri = path_mappers.make_uri(workspace_dir),
    }
end

local mappers_cache = {}

---@param session dap.Session
---@return string?
local function get_workspace_dir(session)
    local dc = session.config and session.config._devcontainers
    return dc and dc.workspace_dir
end

---@param session dap.Session
---@return devcontainers.dap.Mappers?
local function get_mappers(session)
    local workspace_dir = get_workspace_dir(session)
    if not workspace_dir then
        return nil
    end
    if not mappers_cache[workspace_dir] then
        local ok, mappers = pcall(make_mappers, workspace_dir)
        if not ok then
            log.error('Failed to create DAP path mappers for %s: %s', workspace_dir, mappers)
            return nil
        end
        mappers_cache[workspace_dir] = mappers
    end
    return mappers_cache[workspace_dir]
end

---@param session dap.Session
---@return boolean
local function is_devcontainer_session(session)
    return get_workspace_dir(session) ~= nil
end

---@param source dap.Source|nil
---@param map fun(path: string): string?
local function map_source(source, map)
    if type(source) ~= 'table' or type(source.path) ~= 'string' then
        return
    end
    local mapped = map(source.path)
    if mapped and mapped ~= source.path then
        log.trace('map source.path: %s -> %s', source.path, mapped)
        source.path = mapped
    end
end

---@param arguments table
---@param key string
---@param map fun(path: string): string?
local function map_path_field(arguments, key, map)
    local value = arguments[key]
    if type(value) ~= 'string' or value == '' then
        return
    end
    local mapped = map(value)
    if mapped and mapped ~= value then
        log.trace('map %s: %s -> %s', key, value, mapped)
        arguments[key] = mapped
    end
end

---@param command string
---@param arguments any
---@param mappers devcontainers.dap.Mappers
---@return any
local function map_request_args(command, arguments, mappers)
    if type(arguments) ~= 'table' then
        return arguments
    end

    local map_path = mappers.plain.client2server

    if command == 'setBreakpoints' then
        map_source(arguments.source, map_path)
    elseif command == 'launch' or command == 'attach' then
        map_path_field(arguments, 'program', map_path)
        map_path_field(arguments, 'cwd', map_path)
        map_path_field(arguments, 'envFile', map_path)
        map_source(arguments.source, map_path)
    end

    return arguments
end

---@param session dap.Session
function M.attach_session(session)
    if session._devcontainers_request_wrapped then
        return
    end
    if not is_devcontainer_session(session) then
        return
    end

    local mappers = get_mappers(session)
    if not mappers then
        return
    end

    session._devcontainers_request_wrapped = true
    local orig_request = session.request
    function session:request(command, arguments, on_result)
        if is_devcontainer_session(self) then
            local m = get_mappers(self)
            if m then
                arguments = map_request_args(command, arguments, m)
            end
        end
        return orig_request(self, command, arguments, on_result)
    end

    local handlers = session.handlers
    local reverse_requests = handlers and handlers.reverse_requests
    local orig_run_in_terminal = reverse_requests and reverse_requests.runInTerminal
    if type(orig_run_in_terminal) == 'function' then
        reverse_requests.runInTerminal = function(s, request)
            if is_devcontainer_session(s) then
                local workspace_dir = get_workspace_dir(s)
                local m = get_mappers(s)
                local args = request.arguments
                if workspace_dir and m and type(args) == 'table' and type(args.args) == 'table' and #args.args > 0 then
                    args.args = cli.cmd(workspace_dir, 'exec', unpack(args.args))
                    args.cwd = workspace_dir
                end
            end
            return orig_run_in_terminal(s, request)
        end
    end

    log.debug('Wrapped session.request for devcontainer DAP session: %s', get_workspace_dir(session))
end

local RESPONSE_SOURCE_PATHS = {
    stackTrace = function(response, map)
        for _, frame in ipairs(response.stackFrames or {}) do
            map_source(frame.source, map)
        end
    end,
    scopes = function(response, map)
        for _, scope in ipairs(response.scopes or {}) do
            map_source(scope.source, map)
        end
    end,
    setBreakpoints = function(response, map)
        for _, bp in ipairs(response.breakpoints or {}) do
            map_source(bp.source, map)
        end
    end,
}

local EVENT_SOURCE_PATHS = {
    event_breakpoint = function(body, map)
        local breakpoint = body.breakpoint
        if type(breakpoint) == 'table' then
            map_source(breakpoint.source, map)
        end
    end,
    event_output = function(body, map)
        map_source(body.source, map)
    end,
}

function M.ensure_listeners()
    if listeners_installed then
        return
    end
    listeners_installed = true

    dap.listeners.before.initialize['devcontainers'] = function(session)
        if is_devcontainer_session(session) then
            M.attach_session(session)
        end
    end

    for command, visit in pairs(RESPONSE_SOURCE_PATHS) do
        dap.listeners.before[command]['devcontainers'] = function(session, err, response)
            if err or not is_devcontainer_session(session) or type(response) ~= 'table' then
                return
            end
            local mappers = get_mappers(session)
            if not mappers then
                return
            end
            visit(response, mappers.plain.server2client)
        end
    end

    for event, visit in pairs(EVENT_SOURCE_PATHS) do
        dap.listeners.before[event]['devcontainers'] = function(session, body)
            if not is_devcontainer_session(session) or type(body) ~= 'table' then
                return
            end
            local mappers = get_mappers(session)
            if not mappers then
                return
            end
            visit(body, mappers.plain.server2client)
        end
    end

    log.debug('Installed devcontainers DAP listeners')
end

--- Mark config as devcontainer-mapped and ensure listeners are installed.
---@param config dap.Configuration
---@param workspace_dir string
function M.mark_config(config, workspace_dir)
    M.ensure_listeners()
    config._devcontainers = vim.tbl_extend('force', config._devcontainers or {}, {
        workspace_dir = workspace_dir,
    })
end

return M
