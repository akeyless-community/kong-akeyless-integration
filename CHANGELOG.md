# Changelog

## [0.1.3] - 2026-12-22

### Security

- A vault reference could override `gateway_url` and send the vault's credentials to another server, or override `path_prefix` and read secrets outside it. The gateway and the final secret path are now checked against operator-set allowlists. Affects 0.1.2 and earlier. If untrusted users could write references, rotate the vault's credentials.
- Error messages redact access keys, Universal Identity tokens, and cloud and Kubernetes identity tokens, not only `t-` tokens.
- A cached login token is dropped when Akeyless returns 401, followed by one new login attempt.
- Responses over 1 MiB are rejected.

### Breaking

- `AKEYLESS_KONG_ALLOWED_GATEWAY_URLS` and `AKEYLESS_KONG_ALLOWED_PATH_PREFIXES` must be set in the Kong environment. The vault does not resolve secrets without them.

## [0.1.2] - 2026-12-21

### Fixed

- Kong 3.9 rejected the vault schema at startup: Kong checks `match` with Lua patterns, so the PCRE-style regexes were invalid. The `gateway_url`, `path_prefix`, and k8s token path checks now use `custom_validator` functions.
- Docker Compose sets `KONG_VAULTS=bundled,akeyless` and `KONG_LUA_PACKAGE_PATH=/custom-code/?.lua;;`, which Kong needs to load the backend.

### Changed

- Module layout matches Kong's custom vault convention: the strategy is `kong/vaults/akeyless.lua` (was `kong/vaults/akeyless/init.lua`) and the schema stays at `kong/vaults/akeyless/schema.lua`. Mounts must point at `vault-strategy/kong/vaults` (see `examples/docker-compose.yml`).
- Docs: Konnect is not supported for custom vault backends (self-managed Kong only).

## [0.1.1] - 2026-12-16

### Security

- Auth token cache isolation: `AUTH_CACHE` is keyed by a SHA-256 digest of the credential material plus the auth configuration, to prevent cross-vault token reuse.
- Kubernetes service account token path is restricted to `/var/run/secrets/` or `/run/secrets/` without traversal. The token is no longer read in `fetch_gcp_cloud_id()`.
- `gateway_url` requires `https://` with no userinfo, query, or fragment. Traversal segments are rejected in `join_path()`.
- HTTP error responses are sanitized, scripts no longer print plaintext secrets, and Docker Compose binds the Kong Admin API and GUI to `127.0.0.1`.
- Added the Lua security unit test suite (`tests/test_akeyless_vault.lua`).

> Note: 0.1.1 has the schema issue fixed in 0.1.2. Kong 3.9 does not start with 0.1.1 as shipped.

## [0.1.0] - 2026-06-16

### Added

- Kong Gateway vault strategy (`kong.vaults.akeyless`) for Akeyless Secrets Manager
- Auth methods: `api_key`, `token`, `kubernetes`, `aws_iam`, `azure_ad`, `gcp`, `universal_identity`
- LuaRocks package spec for joint QA with Kong engineering
- Docker Compose demo, decK example, validation scripts
- Kong-format how-to and partner submission playbook
