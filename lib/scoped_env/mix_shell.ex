defmodule ScopedEnv.MixShell do
  @moduledoc """
  A Mix shell chosen per test. `Mix.shell/1` is node-global, so install this dispatcher once for
  the whole run (`ScopedEnv.MixShell.install!()` in test_helper.exs). It is `Mix.Shell.IO` unless
  the test called `capture/0`, and then `Mix.Shell.Process`, which sends the test
  `{:mix_shell, kind, [message]}`.
  """
  @behaviour Mix.Shell

  @doc "Installs this dispatcher as the Mix shell."
  @spec install!() :: :ok
  def install! do
    Mix.shell(__MODULE__)
    :ok
  end

  @doc "Routes this test's Mix output to its mailbox, as `Mix.Shell.Process` does."
  @spec capture() :: :ok
  def capture do
    install!()
    ScopedEnv.Test.put_env(:scoped_env, :mix_shell, Mix.Shell.Process)
  end

  defp shell, do: ScopedEnv.get_env(:scoped_env, :mix_shell, Mix.Shell.IO)

  @impl true
  def print_app, do: shell().print_app()
  @impl true
  def info(message), do: shell().info(message)
  @impl true
  def error(message), do: shell().error(message)
  @impl true
  def prompt(message), do: shell().prompt(message)
  @impl true
  def yes?(message, options \\ []), do: shell().yes?(message, options)
  @impl true
  def cmd(command, options \\ []), do: shell().cmd(command, options)
end
