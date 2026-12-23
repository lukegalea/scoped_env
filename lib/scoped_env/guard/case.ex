defmodule ScopedEnv.Guard.Case do
  @moduledoc """
  A whole serial-files guard as one test module. A host adopts it in three lines:

      defmodule MyApp.SerialFilesGuardTest do
        use ScopedEnv.Guard.Case, serial_seed: "test/serial_files.txt"
      end

  It reads `test/**/*_test.exs` and the helpers in `test/support/**/*.ex` (plain file reads, no
  compilation, no database) and fails when:

    * a test file that is not `async: true` is not on the seed list and has no comment within 4
      lines above its `async: false` naming the global resource that forces it;
    * a seed entry is gone or now async (the list only shrinks);
    * an async file writes node-global state (`ScopedEnv.Guard.needles/0`, or a
      `:global_writers` entry), itself or through a helper it calls, imports, `use`s or names in
      `setup`, unless it is on `:global_write_allow`. Calls resolve through `alias` (`alias X`,
      `alias X, as: Y`, `alias X.{A, B}`) and `import`, in test files, helpers and
      `:global_writer_paths` alike;
    * an allowed file is gone, or no longer writes (the list only shrinks);
    * a `:helper_write_allow` entry writes nothing once the other entries are taken out, or names
      a function defined nowhere;
    * a `:global_writers` entry is defined nowhere: in no file read and not exported by a module
      that loads, so a renamed writer cannot leave its check checking nothing.

  Options:

    * `:serial_seed` (required) - the test files serial today: a list of paths, or the path of a
      file listing one per line (`#` starts a comment line).
    * `:global_write_allow` - async test files that still write node-global state. Say why next to
      the list.
    * `:helper_write_allow` - `%{{module, fun} => why an async file may call it}`: helper functions
      whose write is safe under concurrency, such as a memoised `:persistent_term` cache or a
      telemetry handler with a unique id that forwards only to its caller. An entry may be private,
      and then covers only the private function: a public one of the same name is still checked.
      An allowed function does not write as far as its callers are concerned, so name the function
      that makes the write, and every helper that reaches it only through that function is clear.
      An entry that no longer writes, or writes only through another entry, fails. A case template
      whose setup writes is `{Mod, :__using__}`.
    * `:global_writers` - `[{module, fun}]`: the host's own functions that write node-global
      state, such as `{MyApp.Faults, :arm}` over the application environment. A call to one is a
      write, as a needle is.
    * `:global_writer_paths` - globs of library files (`["lib/my_app/showcase/**/*.ex"]`) whose
      functions count as writers when they reach a `:global_writers` entry, in the same file or
      another. Only `:global_writers` count there, not the needles: library code writes
      node-global state for its own reasons, such as a cache filled once, and a static read cannot
      tell that from a write a test makes. Keep the globs to the code tests call: every file is
      parsed once per run.

  A write made where the test file cannot be read for it is out of reach: a LiveView test that
  arms a fault only by sending an event (`render_click/2`) to a handler that calls a writer reaches
  the writer through the socket, not a call, so this guard passes it. Keep such a file
  `async: false` with a comment naming what it arms.

  A call is seen when it names its function: `Mod.fun(...)`, `fun(...)` after an import, a
  capture, `defdelegate`, or a literal module and atom side by side in a call's arguments
  (`apply(Mod, :fun, args)`, `:erpc.call(node, Mod, :fun, args)`). See `ScopedEnv.Guard.Helpers`.

  The checks are also public functions, each taking the options plus the `:tests` and `:helpers`
  paths to read, and returning one message per offence. `config/1` reads the helpers and library
  files once into `:scan`; the checks reuse it.
  """

  alias ScopedEnv.Guard
  alias ScopedEnv.Guard.Helpers

  @reason_within 4

  defmacro __using__(opts) do
    quote do
      use ExUnit.Case, async: true

      @scoped_env_guard Keyword.put(unquote(opts), :self, Path.relative_to_cwd(__ENV__.file))

      # The helpers and library files are read once for every check.
      setup_all do
        %{scoped_env_guard: ScopedEnv.Guard.Case.config(@scoped_env_guard)}
      end

      test "a serial test file is on the seed list or names the global resource that forces it",
           %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.unlisted_serial(guard) == []
      end

      test "every seed entry is still a serial test file, so the list only shrinks",
           %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.stale_seed(guard) == []
      end

      test "an async test file writes no node-global state, itself or through a helper",
           %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.async_writes(guard) == []
      end

      test "every global-write allow entry still writes node-global state, so the list only shrinks",
           %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.stale_global_write_allow(guard) == []
      end

      test "every helper-write allow entry still writes node-global state, so the list only shrinks",
           %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.stale_helper_write_allow(guard) == []
      end

      test "every declared global writer is still defined", %{scoped_env_guard: guard} do
        assert ScopedEnv.Guard.Case.missing_global_writers(guard) == []
      end
    end
  end

  @doc false
  # The options plus the files a guard in the current directory reads, leaving out its own file,
  # and the scan of the helpers and library files the checks share.
  @spec config(keyword()) :: keyword()
  def config(opts) do
    self = Keyword.get(opts, :self)

    opts
    |> Keyword.put_new_lazy(:tests, fn ->
      Enum.reject(Path.wildcard("test/**/*_test.exs"), &(&1 == self))
    end)
    |> Keyword.put_new_lazy(:helpers, fn -> Path.wildcard("test/support/**/*.ex") end)
    |> Keyword.update(:global_writer_paths, [], fn globs ->
      Enum.flat_map(globs, &Path.wildcard/1)
    end)
    |> then(&Keyword.put_new_lazy(&1, :scan, fn -> scan(&1) end))
  end

  @doc "A serial test file that is neither on the seed list nor commented with its reason."
  @spec unlisted_serial(keyword()) :: [String.t()]
  def unlisted_serial(opts) do
    seed = seed(opts)

    for path <- opts[:tests], not async?(path), path not in seed, not reason?(path) do
      "#{path}: not `async: true`. Make it async (ScopedEnv.Test scopes configuration to the test), " <>
        "or write `async: false` with a comment within #{@reason_within} lines above it naming " <>
        "the global resource"
    end
  end

  @doc "A seed entry whose file is gone or now async."
  @spec stale_seed(keyword()) :: [String.t()]
  def stale_seed(opts) do
    for path <- seed(opts), reason = stale_reason(path) do
      "#{path}: #{reason}; delete it from #{seed_name(opts)}"
    end
  end

  @doc "A node-global write in an async file that is not allowed, made directly or through a helper."
  @spec async_writes(keyword()) :: [String.t()]
  def async_writes(opts) do
    allow = Keyword.get(opts, :global_write_allow, [])
    scan = scan(opts)

    for path <- opts[:tests],
        path not in allow,
        async?(path),
        write <- Helpers.called(path, scan),
        do: message(path, write)
  end

  @doc "A `:global_write_allow` entry that is gone, or no longer an async file that writes."
  @spec stale_global_write_allow(keyword()) :: [String.t()]
  def stale_global_write_allow(opts) do
    scan = scan(opts)

    for path <- Keyword.get(opts, :global_write_allow, []),
        not File.exists?(path) or not async?(path) or Helpers.called(path, scan) == [] do
      "#{path}: no longer an async file that writes node-global state; delete it from " <>
        ":global_write_allow"
    end
  end

  @doc """
  A `:helper_write_allow` entry that writes nothing once the other entries are taken out: it no
  longer writes, or it writes only through another allowed entry.
  """
  @spec stale_helper_write_allow(keyword()) :: [String.t()]
  def stale_helper_write_allow(opts) do
    scan = scan(opts)

    for writer <- Helpers.stale_allow(scan) do
      if Helpers.defined?(scan, writer) do
        "#{Helpers.describe(writer)}: no longer writes node-global state except through another " <>
          "allowed entry; delete #{inspect(writer)} from :helper_write_allow"
      else
        "#{Helpers.describe(writer)}: defined nowhere (renamed or removed?); delete " <>
          "#{inspect(writer)} from :helper_write_allow"
      end
    end
  end

  @doc "A `:global_writers` entry defined in no file read and exported by no module that loads."
  @spec missing_global_writers(keyword()) :: [String.t()]
  def missing_global_writers(opts) do
    for writer <- Helpers.missing_writers(scan(opts)) do
      "#{Helpers.describe(writer)}: declared in :global_writers but defined nowhere (renamed or " <>
        "removed?), so nothing checks calls to it; update #{inspect(writer)} in :global_writers"
    end
  end

  defp message(path, write) do
    case Helpers.needle(write) do
      {needle, instead} ->
        "#{path}: `#{String.trim_trailing(needle, "(")}` in an async file; use #{instead}"

      nil ->
        "#{path}: calls #{Helpers.describe(write)}, which writes node-global state; scope it " <>
          "with ScopedEnv.Test, or keep the file serial"
    end
  end

  # The helpers, with the allowed writers taken out before a write spreads to their callers.
  defp scan(opts) do
    Keyword.get_lazy(opts, :scan, fn -> build_scan(opts) end)
  end

  defp build_scan(opts) do
    Helpers.scan(Keyword.get(opts, :helpers, []),
      allow: Map.keys(Keyword.get(opts, :helper_write_allow, %{})),
      global_writers: Keyword.get(opts, :global_writers, []),
      global_writer_paths: Keyword.get(opts, :global_writer_paths, [])
    )
  end

  defp seed(opts) do
    case Keyword.fetch!(opts, :serial_seed) do
      file when is_binary(file) ->
        file
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))

      paths when is_list(paths) ->
        paths
    end
  end

  defp seed_name(opts) do
    case opts[:serial_seed] do
      file when is_binary(file) -> file
      _list -> ":serial_seed"
    end
  end

  defp stale_reason(path) do
    cond do
      not File.exists?(path) -> "gone"
      async?(path) -> "now async"
      true -> nil
    end
  end

  defp async?(path), do: path |> File.read!() |> Guard.async?()

  # Every `async: false` in the file carries a comment above it. A file with no `async: false` at
  # all (ExUnit's default) has no reason.
  defp reason?(path) do
    File.read!(path) =~ "async: false" and
      Guard.undocumented_serial([path], within: @reason_within) == []
  end
end
