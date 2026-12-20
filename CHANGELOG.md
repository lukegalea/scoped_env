# Changelog

## v0.1.0

- `ScopedEnv`: `get_env/3`, `fetch_env!/2`, `os_env/2`, `os_env_all/0` and `owner_chain/0`, with the
  per-process override compiled only when `config :scoped_env, process_overrides?: true`.
- `ScopedEnv.Test`: `start!/0`, `put_env/3`, `delete_env/2`, `merge_env/3`, `put_os_env/2`,
  `delete_os_env/1` and `allow/1`.
- `ScopedEnv.Telemetry.attach_owned/2`, `ScopedEnv.MixShell` and `ScopedEnv.Guard`.
