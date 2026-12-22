-- Standalone Lua security unit tests for kong.vaults.akeyless
-- Run with: lua tests/test_akeyless_vault.lua

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("PASS: " .. name)
  else
    failed = failed + 1
    print("FAIL: " .. name .. " -> " .. tostring(err))
  end
end

-- Minimal JSON encoder/decoder for test payloads
local function json_encode(val)
  local t = type(val)
  if t == "string" then
    return string.format("%q", val)
  elseif t == "number" or t == "boolean" then
    return tostring(val)
  elseif t == "table" then
    if #val > 0 then
      local items = {}
      for i = 1, #val do
        items[i] = json_encode(val[i])
      end
      return "[" .. table.concat(items, ",") .. "]"
    else
      local items = {}
      for k, v in pairs(val) do
        items[#items + 1] = string.format("%q:%s", tostring(k), json_encode(v))
      end
      return "{" .. table.concat(items, ",") .. "}"
    end
  end
  return "null"
end

-- Simple flat-object JSON decoder sufficient for test responses
local function json_decode(str)
  if type(str) ~= "string" then return nil, "not a string" end
  local trimmed = str:match("^%s*(.-)%s*$")
  if trimmed:sub(1, 1) ~= "{" or trimmed:sub(-1) ~= "}" then
    return nil, "invalid json"
  end
  local result = {}
  for k, v in trimmed:gmatch('"([^"]+)"%s*:%s*"([^"]*)"') do
    result[k] = v
  end
  return result
end

-- Mock OpenResty / Kong modules
local current_time = 1000
local http_calls = {}
local http_handler = nil

_G.ngx = {
  time = function() return current_time end,
  decode_base64 = function(s) return s end,
  encode_base64 = function(s) return "b64:" .. s end,
  escape_uri = function(s) return s end,
}

package.preload["kong.meta"] = function()
  return { version = "3.9.0" }
end

package.preload["cjson.safe"] = function()
  return {
    encode = json_encode,
    decode = json_decode,
  }
end

package.preload["resty.sha256"] = function()
  return {
    new = function()
      local buf = ""
      return {
        update = function(_, s)
          buf = buf .. tostring(s)
          return true
        end,
        final = function()
          -- Deterministic mock digest distinct per input
          return "sha256(" .. buf .. ")"
        end,
      }
    end,
  }
end

package.preload["resty.http"] = function()
  return {
    new = function()
      return {
        set_timeout = function() end,
        parse_uri = function(_, url)
          local host, path = url:match("^https://([^/]+)(.*)$")
          return { "https", host, 443, path }
        end,
        connect = function(self, opts)
          assert(opts.ssl_verify == true, "TLS verification must stay on")
          self.host = opts.host
          return true
        end,
        request = function(self, opts)
          local url = "https://" .. self.host .. opts.path
          http_calls[#http_calls + 1] = { url = url, opts = opts }
          assert(http_handler, "http_handler not set")
          local res = http_handler(url, opts)
          local pending = res.body
          res.body_reader = function()
            local chunk = pending
            pending = nil
            return chunk
          end
          return res
        end,
        set_keepalive = function() return true end,
        close = function() return true end,
      }
    end,
  }
end

package.path = "./vault-strategy/?.lua;" .. package.path

-- The strategy reads its allowlists from the environment at load time.
local function load_vault(gateways, prefixes)
  local env = {
    AKEYLESS_KONG_ALLOWED_GATEWAY_URLS = gateways,
    AKEYLESS_KONG_ALLOWED_PATH_PREFIXES = prefixes,
  }
  local real_getenv = os.getenv
  os.getenv = function(name) return env[name] end
  package.loaded["kong.vaults.akeyless"] = nil
  local ok, mod = pcall(require, "kong.vaults.akeyless")
  os.getenv = real_getenv
  assert(ok, mod)
  return mod
end

local vault = load_vault("https://api.akeyless.io", "/kong")

local function reset_http(handler)
  http_calls = {}
  http_handler = handler
end

test("rejects non-HTTPS gateway_url (prevents cleartext credentials / SSRF)", function()
  reset_http(function() error("HTTP should not be called") end)
  local val, err = vault.get({
    gateway_url = "http://api.akeyless.io",
    auth_method = "api_key",
    access_id = "p-1",
    access_key = "k-1",
    path_prefix = "/kong",
  }, "demo/secret")
  assert(val == nil)
  assert(err and err:find("https://", 1, true), "unexpected err: " .. tostring(err))
  assert(#http_calls == 0)
end)

test("rejects gateway_url with embedded credentials, query, or fragment", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, bad_url in ipairs({
    "https://user:pass@api.akeyless.io",
    "https://evil.example#@api.akeyless.io",
    "https://api.akeyless.io?x=1",
  }) do
    local val, err = vault.get({
      gateway_url = bad_url,
      auth_method = "token",
      token = "t-abc",
      path_prefix = "/kong",
    }, "demo/secret")
    assert(val == nil)
    assert(err ~= nil)
  end
  assert(#http_calls == 0)
end)

test("rejects path traversal in resource and path_prefix", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, bad_res in ipairs({
    "../prod/secret",
    "a/../../prod/secret",
    "./secret",
    "bad\\path",
    "",
  }) do
    local val, err = vault.get({
      gateway_url = "https://api.akeyless.io",
      auth_method = "token",
      token = "t-abc",
      path_prefix = "/kong/team-a",
    }, bad_res)
    assert(val == nil)
    assert(err ~= nil)
  end
  assert(#http_calls == 0)
end)

test("rejects arbitrary local file read via k8s_service_account_token_file", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, bad_file in ipairs({
    "/etc/passwd",
    "/etc/kong/kong.conf",
    "/var/run/secrets/../../../etc/passwd",
    "/run/secrets/../etc/shadow",
    "/var/run/secrets/",
  }) do
    local val, err = vault.get({
      gateway_url = "https://api.akeyless.io",
      auth_method = "kubernetes",
      access_id = "p-k8s",
      k8s_auth_config_name = "k8s-cfg",
      k8s_service_account_token_file = bad_file,
      path_prefix = "/kong",
    }, "demo/secret")
    assert(val == nil)
    assert(err ~= nil, "expected error for " .. bad_file)
  end
  assert(#http_calls == 0)
end)

test("isolates AUTH_CACHE across different universal_identity uid_tokens", function()
  reset_http(function(url, opts)
    if url:find("/auth", 1, true) then
      if opts.body:find("u-tenant-A", 1, true) then
        return { status = 200, body = '{"token":"t-token-A"}' }
      elseif opts.body:find("u-tenant-B", 1, true) then
        return { status = 200, body = '{"token":"t-token-B"}' }
      end
      return { status = 401, body = '{"error":"unauthorized"}' }
    elseif url:find("/get-secret-value", 1, true) then
      if opts.body:find("t-token-A", 1, true) then
        return { status = 200, body = '{"/kong/s":"val-A"}' }
      elseif opts.body:find("t-token-B", 1, true) then
        return { status = 200, body = '{"/kong/s":"val-B"}' }
      end
    end
    return { status = 500, body = '{}' }
  end)

  local val_a, err_a = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "universal_identity",
    uid_token = "u-tenant-A",
    path_prefix = "/kong",
  }, "s")
  assert(val_a == "val-A", tostring(err_a))

  local val_b, err_b = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "universal_identity",
    uid_token = "u-tenant-B",
    path_prefix = "/kong",
  }, "s")
  assert(val_b == "val-B", "Cross-vault cache collision! Got: " .. tostring(val_b) .. " err: " .. tostring(err_b))
end)

test("isolates AUTH_CACHE when api_key access_key differs for same access_id", function()
  reset_http(function(url, opts)
    if url:find("/auth", 1, true) then
      if opts.body:find("good-key", 1, true) then
        return { status = 200, body = '{"token":"t-good"}' }
      end
      return { status = 401, body = '{"error":"bad key"}' }
    elseif url:find("/get-secret-value", 1, true) then
      return { status = 200, body = '{"/kong/s":"secret-ok"}' }
    end
    return { status = 500, body = '{}' }
  end)

  local val1, err1 = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "api_key",
    access_id = "p-shared",
    access_key = "good-key",
    path_prefix = "/kong",
  }, "s")
  assert(val1 == "secret-ok", tostring(err1))

  local val2, err2 = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "api_key",
    access_id = "p-shared",
    access_key = "wrong-key",
    path_prefix = "/kong",
  }, "s")
  assert(val2 == nil, "Wrong access_key reused cached token!")
  assert(err2 and err2:find("401", 1, true))
end)

test("returns error instead of error-message-as-token when token auth lacks token", function()
  reset_http(function() error("HTTP should not be called") end)
  local val, err = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "token",
    token = "",
    path_prefix = "/kong",
  }, "demo/secret")
  assert(val == nil)
  assert(err == "token auth requires config.token", "got: " .. tostring(err))
  assert(#http_calls == 0)
end)

test("redacts tokens and avoids raw body dump in HTTP error messages", function()
  reset_http(function()
    return { status = 403, body = '{"error":"denied for token t-LEAKED-TOKEN-99999"}' }
  end)
  local val, err = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "token",
    token = "t-LEAKED-TOKEN-99999",
    path_prefix = "/kong",
  }, "demo/secret")
  assert(val == nil)
  assert(err and not err:find("t-LEAKED-TOKEN-99999", 1, true), "token leaked in error: " .. tostring(err))
  assert(err:find("[REDACTED]", 1, true), "expected [REDACTED] in: " .. tostring(err))

  reset_http(function()
    return { status = 502, body = "<html>raw proxy error with internal details</html>" }
  end)
  local val2, err2 = vault.get({
    gateway_url = "https://api.akeyless.io",
    auth_method = "token",
    token = "t-abc",
    path_prefix = "/kong",
  }, "demo/secret")
  assert(val2 == nil)
  assert(err2 == "akeyless HTTP 502", "raw non-JSON body leaked: " .. tostring(err2))
end)

local function base_conf(overrides)
  local conf = {
    gateway_url = "https://api.akeyless.io",
    auth_method = "api_key",
    access_id = "p-1",
    access_key = "k+secret/1==",
    path_prefix = "/kong",
  }
  for k, v in pairs(overrides or {}) do
    conf[k] = v
  end
  return conf
end

test("never contacts a gateway outside the allowlist (reference override)", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, url in ipairs({
    "https://evil.test",
    "https://api.akeyless.io.evil.test",
    "https://api.akeyless.io:8443",
    "https://api.akeyless.io/other",
  }) do
    local val, err = vault.get(base_conf({ gateway_url = url }), "s")
    assert(val == nil and err:find("ALLOWED_GATEWAY_URLS", 1, true), url .. ": " .. tostring(err))
  end
  assert(#http_calls == 0)
end)

test("never requests a path outside the allowed prefixes (reference override)", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, prefix in ipairs({ "/team-b", "/kong-other", "/", "" }) do
    local val, err = vault.get(base_conf({ path_prefix = prefix }), "s")
    assert(val == nil and err:find("ALLOWED_PATH_PREFIXES", 1, true), prefix .. ": " .. tostring(err))
  end
  -- Kong drops an override that fails validation, leaving no prefix at all
  local conf = base_conf()
  conf.path_prefix = nil
  assert(vault.get(conf, "s") == nil)
  assert(#http_calls == 0)
end)

test("fails closed when an allowlist is missing or invalid", function()
  reset_http(function() error("HTTP should not be called") end)
  for _, env in ipairs({
    { nil, "/kong" },
    { "https://api.akeyless.io", nil },
    { " , ", "/kong" },
    { "http://api.akeyless.io", "/kong" },
    { "https://api.akeyless.io", "kong" },
  }) do
    local val, err = load_vault(env[1], env[2]).get(base_conf(), "s")
    assert(val == nil and err:find("AKEYLESS_KONG_ALLOWED_", 1, true), tostring(err))
  end
  assert(#http_calls == 0)
end)

test("logs in again once when a cached token is rejected", function()
  local logins, valid = 0, "t-1"
  reset_http(function(url, opts)
    if url:find("/auth", 1, true) then
      logins = logins + 1
      valid = "t-" .. logins
      return { status = 200, body = '{"token":"' .. valid .. '"}' }
    end
    if opts.body:find('"' .. valid .. '"', 1, true) then
      return { status = 200, body = '{"/kong/s":"ok"}' }
    end
    return { status = 401, body = '{"error":"expired"}' }
  end)
  local conf = base_conf({ access_key = "relogin" })
  assert(vault.get(conf, "s") == "ok" and logins == 1)
  assert(vault.get(conf, "s") == "ok" and logins == 1, "token should be cached")
  valid = "revoked"
  assert(vault.get(conf, "s") == "ok" and logins == 2)

  -- a token that is always rejected must not loop
  valid = "revoked"
  reset_http(function(url)
    if url:find("/auth", 1, true) then
      return { status = 200, body = '{"token":"t-x"}' }
    end
    return { status = 401, body = '{"error":"no"}' }
  end)
  assert(vault.get(conf, "s") == nil)
  assert(#http_calls == 3, "expected get, login, get; saw " .. #http_calls)
end)

test("rejects oversized responses", function()
  reset_http(function()
    return { status = 200, body = string.rep("x", 1024 * 1024 + 1) }
  end)
  local val, err = vault.get(base_conf({ access_key = "big" }), "s")
  assert(val == nil and err:find("exceeds", 1, true), tostring(err))
end)

test("redacts access keys and UID tokens echoed by the server", function()
  reset_http(function()
    return { status = 401, body = '{"error":"bad key k+secret/1== or u-LEAKED-1 for part-time"}' }
  end)
  local _, err = vault.get(base_conf(), "s")
  assert(not err:find("k+secret/1==", 1, true) and not err:find("LEAKED", 1, true), err)
  assert(err:find("part-time", 1, true), "ordinary words must survive: " .. err)
end)

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
  os.exit(1)
end
