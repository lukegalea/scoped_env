defmodule ScopedEnv.Telemetry do
  @moduledoc """
  Telemetry handlers scoped to one test. `:telemetry.attach/4` is node-global: a handler that sends
  every event to the test pid would also receive the events of tests running at the same time.
  Needs the `:telemetry` dependency.
  """

  @compile {:no_warn_undefined, [:telemetry, ExUnit.Callbacks]}

  @doc """
  Attaches a handler for `events` that forwards only the events emitted by this test's process tree
  (`ScopedEnv.owner_chain/0`), as `format.(event, measurements, metadata)`; the default format is
  `{:telemetry, event, measurements, metadata}`. Detached when the test exits. Returns the handler id.
  """
  @spec attach_owned([[atom()]], keyword()) :: term()
  def attach_owned(events, opts \\ []) do
    owner = self()
    id = {__MODULE__, owner, make_ref()}
    format = Keyword.get(opts, :format, &{:telemetry, &1, &2, &3})

    :ok =
      :telemetry.attach_many(id, events, &__MODULE__.handle/4, %{owner: owner, format: format})

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(id) end)
    id
  end

  @doc false
  def handle(event, measurements, metadata, %{owner: owner, format: format}) do
    if owner in ScopedEnv.owner_chain() do
      send(owner, format.(event, measurements, metadata))
    end

    :ok
  end
end
