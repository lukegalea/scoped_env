# scoped_env

Application and OS environment reads that a test can override for its own process tree, so a test
that changes configuration can run with `async: true`.

`Application.put_env/3` and `System.put_env/2` are node-global. A test that uses them to switch a
setting changes it for every test running at the same time, so it has to run serially. `scoped_env`
gives the code under test one place to read configuration from, and gives each test a private layer
over it:

```elixir
# lib/my_app/brand.ex
def product_name, do: ScopedEnv.get_env(:my_app, :product_name, "My App")

# test/my_app/brand_test.exs
use ExUnit.Case, async: true

test "a deployment renames itself" do
  ScopedEnv.Test.put_env(:my_app, :product_name, "Acme")
  assert MyApp.Brand.product_name() == "Acme"
end
```

Outside test, `ScopedEnv.get_env/3` is `Application.get_env/3` and nothing else: the override path is
compiled only when the host asks for it.

## Install

Not on Hex. Pin a git ref:

```elixir
{:scoped_env, github: "lukegalea/scoped_env", tag: "v0.1.0"}
```

```elixir
# config/test.exs
config :scoped_env, process_overrides?: true
```

```elixir
# test/test_helper.exs
ScopedEnv.Test.start!()
ExUnit.start()
```

`process_overrides?` is read at compile time. After changing it, run
`mix deps.compile scoped_env --force`.

## Who sees an override

The nearest owner in this list wins, and a process outside it reads the global value:

1. the process itself;
2. its `$callers`: `Task`s, `Task.Supervisor` children, LiveViews and anything else that records
   the process that asked for it;
3. its `$ancestors`: children started with `start_supervised!/1`;
4. any process the test passed to `ScopedEnv.Test.allow/1`.

A bare `spawn` or a long-lived named server started before the test is outside the tree. Such a test
fails on its first run, not intermittently: the reader sees the global value, not another test's.

Overrides are removed when the test exits. Call the setters from `setup` or the test body, never
`setup_all`, whose process is not in the test's tree.

## API

| | |
|---|---|
| `ScopedEnv.get_env/3`, `fetch_env!/2` | `Application.get_env/3`, `fetch_env!/2` with the override applied |
| `ScopedEnv.os_env/2`, `os_env_all/0` | `System.get_env/2`, `get_env/0` with the override applied |
| `ScopedEnv.owner_chain/0` | the processes whose overrides this process sees, nearest first |
| `ScopedEnv.Test.put_env/3`, `delete_env/2`, `merge_env/3` | override, unset or merge an application key |
| `ScopedEnv.Test.put_os_env/2`, `delete_os_env/1` | override or unset an OS variable |
| `ScopedEnv.Test.allow/1` | let a process outside the tree see this test's overrides |
| `ScopedEnv.Telemetry.attach_owned/2` | a telemetry handler that forwards only this test's events (needs `:telemetry`) |
| `ScopedEnv.MixShell` | a Mix shell chosen per test: `install!/0` once, `capture/0` per test |
| `ScopedEnv.Guard` | static checks for a guard test: no global writes in async files, a reason on every `async: false` |
| `ScopedEnv.Guard.Case` | the whole guard as one test module, with a seed list of serial files and allow lists that only shrink |

## A guard test

```elixir
defmodule MyApp.SerialFilesGuardTest do
  use ScopedEnv.Guard.Case, serial_seed: "test/serial_files.txt"
end
```

It reads `test/**/*_test.exs` and the helpers in `test/support/**/*.ex`, with no compilation and
no database, and fails when:

- a serial test file is neither on the seed list nor commented, within 4 lines above its
  `async: false`, with the global resource that forces it;
- an async file writes node-global state (`Application.put_env`, `System.put_env`,
  `Logger.configure`, `:telemetry.attach` and the rest of `ScopedEnv.Guard.needles/0`), itself or
  through a helper it calls, imports, `use`s or names in `setup`;
- an entry on the seed list or an allow list is gone or no longer needed, so the lists only
  shrink.

`:serial_seed` is a list of paths or the path of a file with one per line. `:global_write_allow`
lists async files that still write, and `:helper_write_allow` maps `{module, fun}` to why an async
file may call that writing helper (a memoised `:persistent_term` cache, say). Name the function
that makes the write, even a private one: its callers are clear too. `:global_writers` names your
own functions that write node-global state (a declared writer that no longer exists fails), and
`:global_writer_paths` the `lib/` files whose functions reach them. Calls resolve through `alias`
and `import`, and a call by name (`apply(Mod, :fun, args)`) counts. Say why next to each list. The primitives (`ScopedEnv.Guard.global_writes/2`, `undocumented_serial/2`) are public for
checks of your own.

## What stays serial

Some tests really do change node-global state: `Logger.configure/1`, a database sandbox in shared
mode, DDL, `:peer` nodes, `:persistent_term`, or an exact or negative assertion on captured
`:stderr`. Keep those `async: false` with a comment saying which global resource forces it.

## License

MIT
