defmodule ScopedEnv.MixShellTest do
  # async: false -- install!/0 replaces the node-global Mix shell; the previous one is restored on exit.
  use ExUnit.Case, async: false

  setup do
    previous = Mix.shell()
    on_exit(fn -> Mix.shell(previous) end)
  end

  test "capture/0 sends this test's Mix output to its mailbox" do
    ScopedEnv.MixShell.capture()
    Mix.shell().info("hello")
    assert_receive {:mix_shell, :info, ["hello"]}
  end

  test "without capture/0 a process reads Mix.Shell.IO" do
    ScopedEnv.MixShell.install!()
    assert ScopedEnv.get_env(:scoped_env, :mix_shell, Mix.Shell.IO) == Mix.Shell.IO
  end
end
