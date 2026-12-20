defmodule ScopedEnvTest do
  use ExUnit.Case, async: true

  alias ScopedEnv.Test, as: Env

  # A key no other test reads, so the global side is always unset.
  @app :scoped_env_test

  defmodule Reader do
    @moduledoc false
    use GenServer

    def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
    def init(opts), do: {:ok, opts}

    def handle_call({:get, key}, _from, state),
      do: {:reply, ScopedEnv.get_env(:scoped_env_test, key), state}
  end

  test "outside an override the read is the application environment" do
    assert ScopedEnv.get_env(@app, :unset) == nil
    assert ScopedEnv.get_env(@app, :unset, :fallback) == :fallback
    assert ScopedEnv.get_env(:scoped_env, :process_overrides?) == true
    assert ScopedEnv.overrides?()
  end

  test "the test process, a Task and a supervised child see the override" do
    Env.put_env(@app, :key, :mine)

    assert ScopedEnv.get_env(@app, :key) == :mine
    assert ScopedEnv.fetch_env!(@app, :key) == :mine
    assert Task.async(fn -> ScopedEnv.get_env(@app, :key) end) |> Task.await() == :mine

    pid = start_supervised!(Reader)
    assert GenServer.call(pid, {:get, :key}) == :mine
  end

  test "a Task.Supervisor child sees the override" do
    Env.put_env(@app, :key, :mine)
    {:ok, sup} = Task.Supervisor.start_link()
    task = Task.Supervisor.async(sup, fn -> ScopedEnv.get_env(@app, :key) end)
    assert Task.await(task) == :mine
  end

  test "a process outside the tree reads the global value" do
    Env.put_env(@app, :key, :mine)
    parent = self()
    spawn(fn -> send(parent, {:read, ScopedEnv.get_env(@app, :key, :global)}) end)
    assert_receive {:read, :global}
  end

  test "two tests' overrides of one key do not see each other" do
    Env.put_env(@app, :shared, :outer)
    parent = self()

    # A process outside the tree stands in for a concurrent test with its own override.
    spawn(fn ->
      :ets.insert(ScopedEnv.table(), {{self(), {:app, @app, :shared}}, :inner})
      send(parent, {:other, ScopedEnv.get_env(@app, :shared)})
      :ets.delete(ScopedEnv.table(), {self(), {:app, @app, :shared}})
    end)

    assert_receive {:other, :inner}
    assert ScopedEnv.get_env(@app, :shared) == :outer
  end

  test "allow/1 extends the tree to an unrelated process" do
    Env.put_env(@app, :key, :mine)
    parent = self()

    pid =
      spawn(fn ->
        receive do
          :go -> send(parent, {:read, ScopedEnv.get_env(@app, :key, :global)})
        end
      end)

    Env.allow(pid)
    send(pid, :go)
    assert_receive {:read, :mine}
  end

  test "delete_env makes the key unset, nil stays nil" do
    Env.put_env(@app, :key, :mine)
    Env.delete_env(@app, :key)
    assert ScopedEnv.get_env(@app, :key, :default) == :default
    assert_raise ArgumentError, fn -> ScopedEnv.fetch_env!(@app, :key) end

    Env.put_env(@app, :key, nil)
    assert ScopedEnv.get_env(@app, :key, :default) == nil
  end

  test "merge_env layers over the visible value" do
    Env.put_env(@app, :opts, a: 1, b: 2)
    Env.merge_env(@app, :opts, b: 3)
    assert ScopedEnv.get_env(@app, :opts) == [a: 1, b: 3]
  end

  test "OS overrides apply to os_env/2 and os_env_all/0 and can delete" do
    name = "SCOPED_ENV_TEST_#{System.unique_integer([:positive])}"
    assert ScopedEnv.os_env(name) == nil
    assert ScopedEnv.os_env(name, "d") == "d"

    Env.put_os_env(name, "v")
    assert ScopedEnv.os_env(name) == "v"
    assert ScopedEnv.os_env_all()[name] == "v"

    Env.delete_os_env(name)
    assert ScopedEnv.os_env(name, "d") == "d"
    refute Map.has_key?(ScopedEnv.os_env_all(), name)
  end

  test "an override is removed when its test exits" do
    owner = self()

    # on_exit callbacks run last-registered first: the cleanup runs before this check.
    on_exit(fn ->
      assert :ets.match(ScopedEnv.table(), {{owner, :_}, :_}) == []
    end)

    Env.put_env(@app, :leak, :set)
    Env.put_os_env("SCOPED_ENV_TEST_LEAK", "set")
    refute :ets.match(ScopedEnv.table(), {{owner, :_}, :_}) == []
  end
end
