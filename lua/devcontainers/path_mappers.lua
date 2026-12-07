local M = {}

local cache = require('devcontainers.cache')
local docker = require('devcontainers.docker')

M.URI_SCHEME_PATTERN = '^([a-zA-Z]+[a-zA-Z0-9.+-]*):.*'

---@alias devcontainers.path_mappers.Direction 'client2server'|'server2client'
---@alias devcontainers.path_mappers.MapFn fun(path: string): string?

---@class devcontainers.path_mappers.PerDirection<T>
---@field client2server T
---@field server2client T

---@class devcontainers.path_mappers.Mappers: devcontainers.path_mappers.PerDirection<devcontainers.path_mappers.MapFn>
---@field client2server devcontainers.path_mappers.MapFn
---@field server2client devcontainers.path_mappers.MapFn
---@field remote_dir string
---@field workspace_dir string
---@field container_name string

---@param path string
---@param from string
---@param to string
---@return string?
local function replace_prefix(path, from, to)
    if path == from then
        return to
    end
    local prefix = from
    if not vim.endswith(prefix, '/') then
        prefix = prefix .. '/'
    end
    if vim.startswith(path, prefix) then
        return to .. path:sub(#from + 1)
    end
    return nil
end

---@param uri string
---@return string? container
---@return string? path
local function parse_container_uri(uri)
    local scheme = uri:match(M.URI_SCHEME_PATTERN)
    if scheme ~= 'docker' and scheme ~= 'podman' then
        return nil, nil
    end
    local container, path = uri:match(string.format('^%s://?/?([^/]+)(/.*)', scheme))
    if container and path then
        return container, path
    end
    return nil, nil
end

---@param workspace_dir string
---@return devcontainers.path_mappers.Mappers
function M.make_plain(workspace_dir)
    local info = cache.get(workspace_dir)
    local remote_dir = info.remote_dir
    local container_name = info.container_name
    if vim.startswith(container_name, '/') then
        container_name = container_name:sub(2)
    end

    local function client2server(path)
        if type(path) ~= 'string' or path == '' then
            return nil
        end

        local container, container_path = parse_container_uri(path)
        if container and container_path then
            local name = container
            if vim.startswith(name, '/') then
                name = name:sub(2)
            end
            if name == container_name then
                return container_path
            end
            return nil
        end

        return replace_prefix(path, workspace_dir, remote_dir)
    end

    local function server2client(path)
        if type(path) ~= 'string' or path == '' then
            return nil
        end
        local mapped = replace_prefix(path, remote_dir, workspace_dir)
        if mapped then
            return mapped
        end
        if vim.startswith(path, '/') then
            return docker.uri_from_container_name(info.container_name, vim.fs.normalize(path))
        end
        return nil
    end

    return {
        client2server = client2server,
        server2client = server2client,
        remote_dir = remote_dir,
        workspace_dir = workspace_dir,
        container_name = info.container_name,
    }
end

---@param workspace_dir string
---@return devcontainers.path_mappers.Mappers
function M.make_uri(workspace_dir)
    local plain = M.make_plain(workspace_dir)

    local function client2server(uri)
        if type(uri) ~= 'string' or uri == '' then
            return nil
        end
        local scheme = uri:match(M.URI_SCHEME_PATTERN)
        if scheme == 'file' then
            local mapped = plain.client2server(vim.uri_to_fname(uri))
            if mapped then
                return vim.uri_from_fname(mapped)
            end
            return nil
        elseif scheme == 'docker' or scheme == 'podman' then
            local mapped = plain.client2server(uri)
            if mapped then
                return vim.uri_from_fname(mapped)
            end
            return nil
        end
        return nil
    end

    local function server2client(uri)
        if type(uri) ~= 'string' or uri == '' then
            return nil
        end
        local scheme = uri:match(M.URI_SCHEME_PATTERN)
        if scheme == 'file' then
            local mapped = plain.server2client(vim.uri_to_fname(uri))
            if not mapped then
                return nil
            end
            if mapped:match(M.URI_SCHEME_PATTERN) then
                return mapped
            end
            return vim.uri_from_fname(mapped)
        elseif scheme == 'docker' or scheme == 'podman' then
            return nil
        end
        return nil
    end

    return {
        client2server = client2server,
        server2client = server2client,
        remote_dir = plain.remote_dir,
        workspace_dir = plain.workspace_dir,
        container_name = plain.container_name,
    }
end

return M
