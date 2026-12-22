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
    * an async file writes node-global state (`ScopedEnv.Guard.needles/0`), itself or through a
      helper it calls, imports, `use`s or names in `setup`, unless it is on `:global_write_allow`;
    * an allowed file is gone, or no longer writes (the list only shrinks);
    * a `:helper_write_allow` entry no longer writes.

  Options:

    * `:serial_seed` (required) - the test files serial today: a list of paths, or the path of a
      file listing one per line (`#` starts a comment line).
    * `:global_write_allow` - async test files that still write node-global state. Say why next to
      the list.
    * `:helper_write_allow` - `%{{module, fun} => why an async file may call it}`: helpers whose
      write is safe under concurrency, such as a memoised `:persistent_term` cache or a telemetry
      handler with a unique id that forwards only to its caller. A case template whose setup
      writes is `{Mod, :__using__}`.

  The checks are also public functions, each taking the options plus the `:tests` and `:helpers`
  paths to read, and returning one message per offence.
  """

  alias ScopedEnv.Guard
  alias ScopedEnv.Guard.Helpers

  @reason_within 4

  defmacro __using__(opts) do
    quote do
      use ExUnit.Case, async: true

      @scoped_env_guard Keyword.put(unquote(opts), :self, Path.relative_to_cwd(__ENV__.file))

      defp scoped_env_guard(check) do
        apply(ScopedEnv.Guard.Case, check, [ScopedEnv.Guard.Case.config(@scoped_env_guard)])
      end

      test "a serial test file is on the seed list or names the global resource that forces it" do
        assert scoped_env_guard(:unlisted_serial) == []
      end

      test "every seed entry is still a serial test file, so the list only shrinks" do
        assert scoped_env_guard(:stale_seed) == []
      end

      test "an async test file writes no node-global state, itself or through a helper" do
        assert scoped_env_guard(:async_writes) == []
      end

      test "every global-write allow entry still writes node-global state, so the list only shrinks" do
        assert scoped_env_guard(:stale_global_write_allow) == []
      end

      test "every helper-write allow entry still writes node-global state, so the list only shrinks" do
        assert scoped_env_guard(:stale_helper_write_allow) == []
      end
    end
  end

  @doc false
  # The options plus the files a guard in the current directory reads, leaving out its own file.
  @spec config(keyword()) :: keyword()
  def config(opts) do
    self = Keyword.get(opts, :self)

    opts
    |> Keyword.put_new_lazy(:tests, fn ->
      Enum.reject(Path.wildcard("test/**/*_test.exs"), &(&1 == self))
    end)
    |> Keyword.put_new_lazy(:helpers, fn -> Path.wildcard("test/support/**/*.ex") end)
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
    tests = Enum.reject(opts[:tests], &(&1 in allow))
    writers = writers(opts)

    Guard.global_writes(tests) ++
      for path <- tests, async?(path), writer <- Helpers.called(path, writers) do
        "#{path}: calls #{Helpers.describe(writer)}, which writes node-global state; scope it " <>
          "with ScopedEnv.Test, or keep the file serial"
      end
  end

  @doc "A `:global_write_allow` entry that is gone, or no longer an async file that writes."
  @spec stale_global_write_allow(keyword()) :: [String.t()]
  def stale_global_write_allow(opts) do
    writers = writers(opts)

    for path <- Keyword.get(opts, :global_write_allow, []),
        not File.exists?(path) or
          (Guard.global_writes([path]) == [] and
             not (async?(path) and Helpers.called(path, writers) != [])) do
      "#{path}: no longer an async file that writes node-global state; delete it from " <>
        ":global_write_allow"
    end
  end

  @doc "A `:helper_write_allow` entry that no longer writes node-global state."
  @spec stale_helper_write_allow(keyword()) :: [String.t()]
  def stale_helper_write_allow(opts) do
    writers = Helpers.scan(opts[:helpers]).writers

    for writer <- Map.keys(Keyword.get(opts, :helper_write_allow, %{})), writer not in writers do
      "#{Helpers.describe(writer)}: no longer writes node-global state; delete " <>
        "#{inspect(writer)} from :helper_write_allow"
    end
  end

  # The writing helpers an async file may not call: all of them but the allowed ones.
  defp writers(opts) do
    scan = Helpers.scan(opts[:helpers])
    allowed = Map.keys(Keyword.get(opts, :helper_write_allow, %{}))
    %{scan | writers: MapSet.difference(scan.writers, MapSet.new(allowed))}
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
