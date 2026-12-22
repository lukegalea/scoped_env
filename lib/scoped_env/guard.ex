defmodule ScopedEnv.Guard do
  @moduledoc """
  Static checks that keep an async suite async. `ScopedEnv.Guard.Case` puts them together as one
  test module; use these directly for a check of your own:

      defmodule MyApp.TestIsolationGuardTest do
        use ExUnit.Case, async: true

        test "an async file writes no node-global state" do
          assert ScopedEnv.Guard.global_writes(Path.wildcard("test/**/*_test.exs")) == []
        end
      end

  Plain file reads: no compilation, no database. Lines that are comments are ignored.
  """

  @global_writes [
    {"Application.put_env", "ScopedEnv.Test.put_env/3"},
    {"Application.delete_env", "ScopedEnv.Test.delete_env/2"},
    {"Application.put_all_env", "ScopedEnv.Test.put_env/3"},
    {"System.put_env", "ScopedEnv.Test.put_os_env/2"},
    {"System.delete_env", "ScopedEnv.Test.delete_os_env/1"},
    {"Mix.shell(", "ScopedEnv.MixShell.capture/0"},
    {":persistent_term.put", "a per-test value, or keep the file serial"},
    {":persistent_term.erase", "a per-test value, or keep the file serial"},
    {"Logger.configure", "keep the file serial: the level is global"},
    {"Sandbox.mode(", "nothing: async tests already run in manual mode"},
    {":telemetry.attach(", "ScopedEnv.Telemetry.attach_owned/2"},
    {":telemetry.attach_many(", "ScopedEnv.Telemetry.attach_owned/2"},
    {"Process.register(", "a pid held in the test, or keep the file serial"}
  ]

  @doc "The calls `global_writes/2` refuses in an async file, each with what to use instead."
  @spec needles() :: [{String.t(), String.t()}]
  def needles, do: @global_writes

  @doc """
  One message per node-global write in an async test file among `paths`. Options:

    * `:allow` - paths exempt from the check (say why next to the list).
  """
  @spec global_writes([Path.t()], keyword()) :: [String.t()]
  def global_writes(paths, opts \\ []) do
    allow = Keyword.get(opts, :allow, [])

    for path <- paths,
        path not in allow,
        source = File.read!(path),
        async?(source),
        line <- code_lines(source),
        {needle, instead} <- @global_writes,
        String.contains?(line, needle) do
      "#{path}: `#{needle}` in an async file; use #{instead}"
    end
  end

  @doc """
  One message per `async: false` in `paths` that has no comment in the `within` lines above it
  (default 4) saying which global resource keeps it serial.
  """
  @spec undocumented_serial([Path.t()], keyword()) :: [String.t()]
  def undocumented_serial(paths, opts \\ []) do
    within = Keyword.get(opts, :within, 4)

    for path <- paths,
        lines = path |> File.read!() |> String.split("\n"),
        {line, index} <- Enum.with_index(lines),
        line =~ "async: false",
        not (line =~ ~r/^\s*#/),
        not commented_above?(lines, index, within) do
      "#{path}: `async: false` needs a comment within the #{within} lines above it naming the global resource"
    end
  end

  @doc "Whether a test file's source declares `async: true` on its `use` line."
  @spec async?(String.t()) :: boolean()
  def async?(source), do: String.match?(source, ~r/use [\w.]+,[^\n]*async: true/)

  defp commented_above?(lines, index, within) do
    lines
    |> Enum.slice(max(index - within, 0), min(index, within))
    |> Enum.any?(&(&1 =~ ~r/^\s*#/))
  end

  defp code_lines(source) do
    source
    |> String.split("\n")
    |> Enum.reject(&String.match?(&1, ~r/^\s*#/))
  end
end
