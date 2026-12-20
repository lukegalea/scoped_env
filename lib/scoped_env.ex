defmodule ScopedEnv do
  @moduledoc """
  Reads of application and OS environment that a test can override for its own process tree.

  Outside test these are exactly `Application.get_env/3`, `Application.fetch_env!/2` and
  `System.get_env/2`: the override branch is not compiled. A host turns it on for its test build:

      # config/test.exs
      config :scoped_env, process_overrides?: true

  Then a test sets a value with `ScopedEnv.Test.put_env/3` and only its own process tree sees it:
  the test process, the processes it started with `Task` or `start_supervised!` (`$callers` and
  `$ancestors`), and any process it allowed with `ScopedEnv.Test.allow/1`. The nearest owner wins.
  Every other process, including other tests running at the same time, reads the global value.

  Library and application code reads through this module where a test needs to vary the value.
  """

  @overrides? Application.compile_env(:scoped_env, :process_overrides?, false)
  @table :scoped_env_overrides
  @deleted :"$scoped_env_deleted"

  @doc false
  def table, do: @table

  @doc false
  def deleted, do: @deleted

  @doc "Whether this build reads per-process overrides (`config :scoped_env, process_overrides?: true`)."
  @spec overrides?() :: boolean()
  def overrides?, do: @overrides?

  @doc "`Application.get_env/3`, with this process tree's override applied."
  @spec get_env(atom(), term(), term()) :: term()
  def get_env(app, key, default \\ nil), do: do_get_env(app, key, default)

  @doc "`Application.fetch_env!/2`, with this process tree's override applied."
  @spec fetch_env!(atom(), term()) :: term()
  def fetch_env!(app, key), do: do_fetch_env!(app, key)

  @doc "`System.get_env/2`, with this process tree's override applied."
  @spec os_env(String.t(), String.t() | nil) :: String.t() | nil
  def os_env(name, default \\ nil), do: do_os_env(name, default)

  @doc "`System.get_env/0`, with this process tree's OS overrides applied (nearest owner wins)."
  @spec os_env_all() :: %{String.t() => String.t()}
  def os_env_all, do: do_os_env_all()

  @doc "The processes whose overrides this process sees, nearest first."
  @spec owner_chain() :: [pid()]
  def owner_chain do
    ancestors = for pid <- Process.get(:"$ancestors", []), is_pid(pid), do: pid
    [self() | Process.get(:"$callers", [])] ++ ancestors
  end

  if @overrides? do
    defp do_get_env(app, key, default) do
      case override({:app, app, key}) do
        {:ok, @deleted} -> default
        {:ok, value} -> value
        :none -> Application.get_env(app, key, default)
      end
    end

    defp do_fetch_env!(app, key) do
      case override({:app, app, key}) do
        {:ok, @deleted} ->
          raise ArgumentError,
                "could not fetch application environment #{inspect(key)} for application " <>
                  "#{inspect(app)} (overridden as unset by this test)"

        {:ok, value} ->
          value

        :none ->
          Application.fetch_env!(app, key)
      end
    end

    defp do_os_env(name, default) do
      case override({:os, name}) do
        {:ok, @deleted} -> default
        {:ok, value} -> value
        :none -> System.get_env(name, default)
      end
    end

    defp do_os_env_all do
      Enum.reduce(os_overrides(), System.get_env(), fn
        {name, @deleted}, acc -> Map.delete(acc, name)
        {name, value}, acc -> Map.put(acc, name, value)
      end)
    end

    defp override(key) do
      case :ets.whereis(@table) do
        :undefined -> :none
        tab -> Enum.find_value(owners(tab), :none, &lookup(tab, &1, key))
      end
    end

    defp lookup(tab, pid, key) do
      case :ets.lookup(tab, {pid, key}) do
        [{_, value}] -> {:ok, value}
        [] -> nil
      end
    end

    # A pid allowed by `ScopedEnv.Test.allow/1` resolves to its owner as well.
    defp owners(tab) do
      Enum.flat_map(owner_chain(), fn pid ->
        case :ets.lookup(tab, {pid, :owner}) do
          [{_, owner}] -> [pid, owner]
          [] -> [pid]
        end
      end)
    end

    # Farthest owner first, so the nearest owner's value is applied last and wins.
    defp os_overrides do
      case :ets.whereis(@table) do
        :undefined -> []
        tab -> tab |> owners() |> Enum.reverse() |> Enum.flat_map(&os_rows(tab, &1))
      end
    end

    defp os_rows(tab, pid) do
      for [name, value] <- :ets.match(tab, {{pid, {:os, :"$1"}}, :"$2"}), do: {name, value}
    end
  else
    defp do_get_env(app, key, default), do: Application.get_env(app, key, default)
    defp do_fetch_env!(app, key), do: Application.fetch_env!(app, key)
    defp do_os_env(name, default), do: System.get_env(name, default)
    defp do_os_env_all, do: System.get_env()
  end
end
