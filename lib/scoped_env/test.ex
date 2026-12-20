defmodule ScopedEnv.Test do
  @moduledoc """
  Per-test overrides, read by `ScopedEnv`. Call `start!/0` once from `test_helper.exs`, then call
  the setters from `setup` or a test body (never `setup_all`: that process is not in the test's
  process tree). Every override is removed when the test exits.

  An override is seen by the test process, its `Task`s and LiveViews (`$callers`) and its
  `start_supervised!` children (`$ancestors`). A process outside that tree reads the global value;
  `allow/1` extends the tree.

  The setters raise when the build was compiled without `process_overrides?: true`, because the
  readers would silently ignore the value.
  """

  @compile {:no_warn_undefined, ExUnit.Callbacks}

  @overrides? Application.compile_env(:scoped_env, :process_overrides?, false)

  @doc "Creates the override table. Call once from test_helper.exs; the calling process owns it."
  @spec start!() :: :ok
  def start! do
    if :ets.whereis(ScopedEnv.table()) == :undefined do
      :ets.new(ScopedEnv.table(), [
        :named_table,
        :public,
        :set,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    :ok
  end

  @doc "Overrides `Application.get_env(app, key)` for this test's process tree."
  @spec put_env(atom(), term(), term()) :: :ok
  def put_env(app, key, value), do: put({:app, app, key}, value)

  @doc "Makes `key` read as unset for this test's process tree."
  @spec delete_env(atom(), term()) :: :ok
  def delete_env(app, key), do: put({:app, app, key}, ScopedEnv.deleted())

  @doc "Overrides `key` with `kw` merged over the keyword list this test currently sees."
  @spec merge_env(atom(), term(), keyword()) :: :ok
  def merge_env(app, key, kw),
    do: put_env(app, key, Keyword.merge(ScopedEnv.get_env(app, key, []) || [], kw))

  @doc "Overrides `System.get_env(name)` for this test's process tree."
  @spec put_os_env(String.t(), String.t()) :: :ok
  def put_os_env(name, value) when is_binary(name) and is_binary(value),
    do: put({:os, name}, value)

  @doc "Makes OS variable `name` read as unset for this test's process tree."
  @spec delete_os_env(String.t()) :: :ok
  def delete_os_env(name) when is_binary(name), do: put({:os, name}, ScopedEnv.deleted())

  @doc "Lets `pid`, which is outside this test's process tree, see this test's overrides."
  @spec allow(pid()) :: :ok
  def allow(pid) when is_pid(pid) do
    ready!()
    :ets.insert(ScopedEnv.table(), {{pid, :owner}, self()})
    :ok
  end

  defp put(key, value) do
    ready!()
    :ets.insert(ScopedEnv.table(), {{self(), key}, value})
    :ok
  end

  defp ready! do
    unless @overrides? do
      raise ArgumentError,
            "ScopedEnv overrides are not compiled in: set `config :scoped_env, process_overrides?: true` " <>
              "in config/test.exs and recompile scoped_env (mix deps.compile scoped_env --force)"
    end

    if :ets.whereis(ScopedEnv.table()) == :undefined do
      raise ArgumentError, "call ScopedEnv.Test.start!() from test_helper.exs first"
    end

    cleanup_on_exit()
  end

  defp cleanup_on_exit do
    owner = self()

    unless Process.get({__MODULE__, :cleanup}) do
      Process.put({__MODULE__, :cleanup}, true)

      ExUnit.Callbacks.on_exit({__MODULE__, owner}, fn ->
        :ets.match_delete(ScopedEnv.table(), {{owner, :_}, :_})
        :ets.match_delete(ScopedEnv.table(), {{:_, :owner}, owner})
      end)
    end
  end
end
