defmodule ScopedEnv.TelemetryTest do
  use ExUnit.Case, async: true

  test "forwards the events of this test's process tree only" do
    event = [:scoped_env_test, :ping, :"t#{System.unique_integer([:positive])}"]
    ScopedEnv.Telemetry.attach_owned([event])

    :telemetry.execute(event, %{n: 1}, %{})
    assert_receive {:telemetry, ^event, %{n: 1}, %{}}

    Task.async(fn -> :telemetry.execute(event, %{n: 2}, %{}) end) |> Task.await()
    assert_receive {:telemetry, ^event, %{n: 2}, %{}}

    parent = self()

    spawn(fn ->
      :telemetry.execute(event, %{n: 3}, %{})
      send(parent, :outsider_done)
    end)

    assert_receive :outsider_done
    refute_received {:telemetry, ^event, %{n: 3}, _}
  end

  test "a custom format" do
    event = [:scoped_env_test, :fmt, :"t#{System.unique_integer([:positive])}"]
    ScopedEnv.Telemetry.attach_owned([event], format: fn _e, m, _md -> {:got, m} end)
    :telemetry.execute(event, %{n: 1}, %{})
    assert_receive {:got, %{n: 1}}
  end
end
