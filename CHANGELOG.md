# Changelog

## v0.3.1

Closes gaps where the guard read less than it should:

- A def inside a block at module or file level (`if Code.ensure_loaded?(X) do ... end`,
  `unless`, `for`) is read as a def. Before, such a function was never seen as a writer, so an
  async file calling it passed.
- A call by name is a call: a literal module and a literal atom side by side among a call's
  arguments count as a call of that function (`apply(Mod, :fun, args)`,
  `:erpc.call(node, Mod, :fun, args)`, a helper of that shape), as do `&fun/1` after an import and
  `defdelegate` (with `as:`). Module attributes (`@spec arm(...)`) no longer count as code run by
  `use`.
- A `:helper_write_allow` entry naming a private function covers only the private one. Before, it
  also cleared a public function of the same name in that module.
- A `:global_writers` entry defined nowhere (in no file read, exported by no module that loads)
  fails the new check "every declared global writer is still defined", so a rename cannot leave
  its check checking nothing. A `:helper_write_allow` entry defined nowhere is stale, declared
  writers included.
- `ScopedEnv.Guard.Case` reads the helpers and library files once per guard module (`config/1`
  builds `:scan` in `setup_all`), not once per check.
- `ScopedEnv.Guard.Helpers.missing_writers/1` and `defined?/2` are new.

## v0.3.0

- `:helper_write_allow` entries are taken out before a write spreads to callers, and may name a
  private function. Allow the one function that makes the write, and every helper that reaches it
  only through that function is clear. An entry that writes only through another entry is stale,
  as is one that no longer writes, so the list only shrinks. (Before, allowing a function did not
  clear its callers, so one cache needed an entry per public caller.)
- `:global_writers` names a host's own functions that write node-global state (a fault switch over
  the application environment, say), and `:global_writer_paths` the library files whose functions
  reach them, in the same file or another.
- Test files are read for their syntax, as helpers are: a needle or a writer is seen through
  `alias X`, `alias X, as: Y`, `alias X.{A, B}` and `import`. A needle's text inside a string no
  longer counts, so a `:global_write_allow` entry held only by fixture text goes stale. One message
  per call instead of one per line.
- `ScopedEnv.Guard.Helpers.scan/2` takes `:allow`, `:global_writers` and `:global_writer_paths`;
  `stale_allow/1` and `needle/1` are new; `called/2` also returns the needles a file calls.

## v0.2.0

- `ScopedEnv.Guard.Case`: `use ScopedEnv.Guard.Case, serial_seed: ...` is a whole serial-files
  guard. It refuses an unlisted serial file with no reason comment, a node-global write in an async
  file (directly or through a test helper), and seed or allow entries that are gone or no longer
  needed.
- `ScopedEnv.Guard.Helpers`: which helper functions write node-global state, through `rescue` and
  `after` bodies, macros, nested modules, `__MODULE__`, imports, `use` (a case template's setup)
  and `setup :name`, and which test files reach them.

## v0.1.0

- `ScopedEnv`: `get_env/3`, `fetch_env!/2`, `os_env/2`, `os_env_all/0` and `owner_chain/0`, with the
  per-process override compiled only when `config :scoped_env, process_overrides?: true`.
- `ScopedEnv.Test`: `start!/0`, `put_env/3`, `delete_env/2`, `merge_env/3`, `put_os_env/2`,
  `delete_os_env/1` and `allow/1`.
- `ScopedEnv.Telemetry.attach_owned/2`, `ScopedEnv.MixShell` and `ScopedEnv.Guard`.
