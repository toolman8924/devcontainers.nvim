local function reset_module(name)
  package.loaded[name] = nil
end

local function fresh_path_mappers()
  reset_module('devcontainers.path_mappers')

  package.loaded['devcontainers.cache'] = {
    get = function(workspace_dir)
      return {
        remote_dir = '/workspaces/project',
        container_name = '/my-container',
        workspace_dir = workspace_dir,
      }
    end,
  }

  package.loaded['devcontainers.docker'] = {
    uri_from_container_name = function(container_name, abspath)
      local name = container_name
      if vim.startswith(name, '/') then
        name = name:sub(2)
      end
      return 'docker:///' .. name .. abspath
    end,
  }

  return require('devcontainers.path_mappers')
end

describe('devcontainers.path_mappers plain', function()
  local path_mappers

  before_each(function()
    path_mappers = fresh_path_mappers()
  end)

  it('maps host workspace path to container path (client2server)', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.equals('/workspaces/project/src/main.lua', m.client2server('/home/user/project/src/main.lua'))
    assert.equals('/workspaces/project', m.client2server('/home/user/project'))
  end)

  it('maps docker and podman container URIs to container path (client2server)', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.equals('/workspaces/project/src/main.lua', m.client2server('docker:///my-container/workspaces/project/src/main.lua'))
    assert.equals('/workspaces/project/src/main.lua', m.client2server('podman:///my-container/workspaces/project/src/main.lua'))
  end)

  it('returns nil for non-matching client2server paths', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.is_nil(m.client2server('/tmp/other.lua'))
    assert.is_nil(m.client2server('docker:///other-container/workspaces/project/src/main.lua'))
    assert.is_nil(m.client2server(''))
    assert.is_nil(m.client2server(nil))
  end)

  it('maps container workspace path to host path (server2client)', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.equals('/home/user/project/src/main.lua', m.server2client('/workspaces/project/src/main.lua'))
    assert.equals('/home/user/project', m.server2client('/workspaces/project'))
  end)

  it('maps unmapped absolute container path to docker URI fallback (server2client)', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.equals('docker:///my-container/usr/include/stdio.h', m.server2client('/usr/include/stdio.h'))
  end)

  it('returns nil for non-matching server2client paths', function()
    local m = path_mappers.make_plain('/home/user/project')

    assert.is_nil(m.server2client('relative/path.lua'))
    assert.is_nil(m.server2client(''))
    assert.is_nil(m.server2client(nil))
  end)
end)

describe('devcontainers.path_mappers uri', function()
  local path_mappers

  before_each(function()
    path_mappers = fresh_path_mappers()
  end)

  it('maps host file URI to container file URI (client2server)', function()
    local m = path_mappers.make_uri('/home/user/project')

    assert.equals('file:///workspaces/project/src/main.lua', m.client2server('file:///home/user/project/src/main.lua'))
  end)

  it('maps docker/podman container URI to container file URI (client2server)', function()
    local m = path_mappers.make_uri('/home/user/project')

    assert.equals('file:///workspaces/project/src/main.lua', m.client2server('docker:///my-container/workspaces/project/src/main.lua'))
    assert.equals('file:///workspaces/project/src/main.lua', m.client2server('podman:///my-container/workspaces/project/src/main.lua'))
  end)

  it('returns nil for non-matching client2server URIs', function()
    local m = path_mappers.make_uri('/home/user/project')

    assert.is_nil(m.client2server('file:///tmp/other.lua'))
    assert.is_nil(m.client2server('docker:///other-container/workspaces/project/src/main.lua'))
  end)

  it('maps container file URI to host file URI (server2client)', function()
    local m = path_mappers.make_uri('/home/user/project')

    assert.equals('file:///home/user/project/src/main.lua', m.server2client('file:///workspaces/project/src/main.lua'))
  end)

  it('maps unmapped absolute container file URI to docker URI fallback (server2client)', function()
    local m = path_mappers.make_uri('/home/user/project')

    assert.equals('docker:///my-container/usr/include/stdio.h', m.server2client('file:///usr/include/stdio.h'))
  end)
end)
