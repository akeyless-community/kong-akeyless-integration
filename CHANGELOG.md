# Changelog

## [Unreleased]

### Fixed

- Kong 3.9 rejected the vault schema at startup: `match` uses Lua patterns in Kong, so PCRE-style regexes were invalid. URL, `path_prefix`, and k8s token path checks now use `custom_validator` functions.
- Module layout now matches Kong's custom vault convention: `kong/vaults/akeyless.lua` (strategy) and `kong/vaults/akeyless/schema.lua` (schema).
- Docker Compose sets `KONG_VAULTS=bundled,akeyless` and `KONG_LUA_PACKAGE_PATH=/custom-code/?.lua;;`.
- Docs: Konnect is not supported for custom vault backends (self-managed Kong only).

## [0.1.0] - 2026-06-16

### Added

- Kong Gateway vault strategy (`kong.vaults.akeyless`) for Akeyless Secrets Manager
- Auth methods: `api_key`, `token`, `kubernetes`, `aws_iam`, `azure_ad`, `gcp`, `universal_identity`
- LuaRocks package spec for joint QA with Kong engineering
- Docker Compose demo, decK example, validation scripts
- Kong-format how-to and partner submission playbook
