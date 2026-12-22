defmodule ScopedEnv.Guard.Helpers do
  @moduledoc """
  Which test helpers write node-global state, and which test files reach them.

  `ScopedEnv.Guard.global_writes/2` reads a test file's own lines, so a write made inside a helper
  module under `test/support` is invisible to it. This reads the helpers' syntax instead: a
  function writes when its body makes one of the calls `ScopedEnv.Guard.needles/0` lists, or calls
  a function that does. It follows:

    * `def`, `defp`, `defmacro` and `defmacrop`, including bodies with `rescue`, `catch`, `else`
      or `after`, in nested modules too;
    * calls in the same module, through an alias, an `import` or `__MODULE__`;
    * `use Mod`: Mod's `__using__/1` and its code outside any function (an `ExUnit.CaseTemplate`'s
      `setup` and `using` blocks) count as `{Mod, :__using__}`, and the imports Mod makes are seen
      by the file that uses it;
    * `setup :name`, `setup [:name, {Mod, :name}]` and the same for `setup_all`.

  A call built at runtime (`apply/3`, a module held in a variable) is not seen. `Mix.shell/0`
  reads the shell, so only `Mix.shell/1` counts as a write.

  Plain file reads, no compilation.
  """

  @def_kinds [:def, :defp, :defmacro, :defmacrop]

  defstruct writers: MapSet.new(), imports: %{}, defs: [], direct: MapSet.new(), allow: []

  @typedoc """
  The helpers that write, and the modules each helper module imports. The other fields are what
  `stale_allow/1` needs.
  """
  @type t :: %__MODULE__{
          writers: MapSet.t({module(), atom()}),
          imports: %{module() => [module()]},
          defs: [tuple()],
          direct: MapSet.t({module(), atom()}),
          allow: [{module(), atom()}]
        }

  @doc """
  Reads the helper files among `paths`. Options:

    * `:allow` - `{module, fun}` entries that do not count as writing. They are taken out before a
      write spreads to callers, so allowing the one function that writes (public or private)
      clears every function that reaches the write only through it.
    * `:global_writers` - `{module, fun}` entries that write node-global state the needles do not
      name, such as a host's own `Faults.arm/3`. A call to one counts as a write, as a needle does.
    * `:global_writer_paths` - more files (a host's `lib/`) whose functions count as writers when
      they reach a `:global_writers` entry, across files. Only those entries count there, not the
      needles: library code writes node-global state for its own reasons (a boot-time cache), and
      a static read cannot tell that write from one a test makes.
  """
  @spec scan([Path.t()], keyword()) :: t()
  def scan(paths, opts \\ []) do
    allow = Keyword.get(opts, :allow, [])
    declared = Keyword.get(opts, :global_writers, [])
    modules = Enum.flat_map(paths, &modules/1)
    helper_defs = Enum.flat_map(modules, & &1.defs)

    lib_defs =
      for path <- Keyword.get(opts, :global_writer_paths, []),
          module <- modules(path),
          def <- module.defs,
          do: def

    defs = helper_defs ++ lib_defs

    direct =
      MapSet.new(
        declared ++
          writes_directly(helper_defs, &(&1 in declared or needle(&1) != nil)) ++
          writes_directly(lib_defs, &(&1 in declared))
      )

    writing = spread(defs, MapSet.difference(direct, MapSet.new(allow)), allow)
    callable = MapSet.new(declared ++ for({mod, fun, true, _calls} <- defs, do: {mod, fun}))

    %__MODULE__{
      writers: MapSet.intersection(writing, callable),
      imports: Map.new(modules, &{&1.module, &1.imports}),
      defs: defs,
      direct: direct,
      allow: allow
    }
  end

  @doc """
  The `:allow` entries a scan does not need: an entry that writes nothing once the other entries
  are taken out, either because it no longer writes or because it writes only through another
  allowed entry. Private functions count, so an entry naming one goes stale too.
  """
  @spec stale_allow(t()) :: [{module(), atom()}]
  def stale_allow(%__MODULE__{defs: defs, direct: direct, allow: allow}) do
    for entry <- allow,
        others = List.delete(allow, entry),
        entry not in spread(defs, MapSet.difference(direct, MapSet.new(others)), others),
        do: entry
  end

  @doc """
  The writes the test file at `path` makes: the needles and the writing helpers it calls, by name,
  through an alias, an `import` or a `use`.
  """
  @spec called(Path.t(), t()) :: [{module(), atom()}]
  def called(path, %__MODULE__{} = scan) do
    ast = path |> File.read!() |> Code.string_to_quoted!()
    aliases = aliases(ast, nil)
    own = imports(ast, aliases, nil)
    used = for {mod, :__using__} <- calls(ast, [], aliases, nil), do: mod
    locals = Enum.uniq(own ++ Enum.flat_map(used, &Map.get(scan.imports, &1, [])))

    for hit <- calls(ast, locals, aliases, nil),
        hit in scan.writers or needle(hit) != nil,
        uniq: true,
        do: hit
  end

  @doc """
  The needle a call is, as `{needle, what to use instead}` from `ScopedEnv.Guard.needles/0`, or
  `nil`. A module matches by its last segment, so `alias Ecto.Adapters.SQL.Sandbox, as: DB` then
  `DB.mode(...)` is `Sandbox.mode(`. `Mix.shell/0` is a read and never reaches here.
  """
  @spec needle({module(), atom()}) :: {String.t(), String.t()} | nil
  def needle({mod, fun}) do
    name = Atom.to_string(fun)
    short = short_name(mod)

    Enum.find(ScopedEnv.Guard.needles(), fn {needle, _instead} ->
      [needle_mod, needle_fun] = needle |> String.trim_trailing("(") |> String.split(".")
      needle_mod == short and needle_fun == name
    end)
  end

  @doc "How a writer reads in a message: `Mod.fun`, or `use Mod` for a case template's setup."
  @spec describe({module(), atom()}) :: String.t()
  def describe({mod, :__using__}), do: "use #{inspect(mod)}"
  def describe({mod, fun}), do: "#{inspect(mod)}.#{fun}"

  defp writes_directly(defs, write?) do
    for {mod, fun, _public?, calls} <- defs, Enum.any?(calls, write?), do: {mod, fun}
  end

  # A function that calls a writing one writes too, unless it is allowed.
  defp spread(defs, writing, allow) do
    grown =
      for {mod, fun, _public?, calls} <- defs,
          {mod, fun} not in allow,
          Enum.any?(calls, &(&1 in writing)),
          into: writing,
          do: {mod, fun}

    if grown == writing, do: writing, else: spread(defs, grown, allow)
  end

  defp short_name(mod) when is_atom(mod), do: mod |> inspect() |> String.split(".") |> List.last()

  # One entry per module in the file: its defs as {module, fun, public?, calls}, and its imports.
  defp modules(path), do: path |> File.read!() |> Code.string_to_quoted!() |> modules_in(nil)

  defp modules_in({:defmodule, _, [{:__aliases__, _, parts}, [do: body]]}, outer) do
    mod = if outer, do: Module.concat([outer | parts]), else: concat(parts, nil)
    aliases = aliases(body, mod)
    locals = [mod | imports(body, aliases, mod)]
    nodes = block(body)

    defs =
      for {kind, _, [head, [{:do, _} | _] = clauses]} <- nodes, kind in @def_kinds do
        {mod, fun_name(head), kind in [:def, :defmacro],
         calls(Keyword.values(clauses), locals, aliases, mod)}
      end

    rest = Enum.reject(nodes, &def_or_module?/1)
    using = {mod, :__using__, true, calls(rest, locals, aliases, mod)}
    nested = Enum.flat_map(nodes, &modules_in(&1, mod))

    [%{module: mod, imports: tl(locals), defs: [using | defs]} | nested]
  end

  defp modules_in({:__block__, _, nodes}, outer), do: Enum.flat_map(nodes, &modules_in(&1, outer))
  defp modules_in(_node, _outer), do: []

  defp block({:__block__, _, nodes}), do: nodes
  defp block(node), do: [node]

  defp def_or_module?({kind, _, _}) when kind in [:defmodule | @def_kinds], do: true
  defp def_or_module?(_node), do: false

  defp fun_name({:when, _, [head | _]}), do: fun_name(head)
  defp fun_name({name, _, _}), do: name

  # `{module, fun}` for every call in `ast`. A local call is `{m, fun}` for each module in
  # `locals` (the module itself and what it imports); `use Mod` is `{Mod, :__using__}`.
  defp calls(ast, locals, aliases, self) do
    {_ast, acc} =
      Macro.prewalk(ast, [], fn
        {:use, _, [mod_ast | _]} = node, acc ->
          {node, prepend(acc, [{expand(mod_ast, aliases, self), :__using__}])}

        {setup, _, [names]} = node, acc when setup in [:setup, :setup_all] ->
          {node, prepend(acc, setup_calls(names, locals, aliases, self))}

        {{:., _, [{:__aliases__, _, [:Mix]}, :shell]}, _, []} = node, acc ->
          {node, acc}

        {{:., _, [mod_ast, fun]}, _, _} = node, acc when is_atom(fun) ->
          {node, prepend(acc, [{expand(mod_ast, aliases, self), fun}])}

        {fun, _, args} = node, acc when is_atom(fun) and is_list(args) ->
          {node, prepend(acc, for(mod <- locals, do: {mod, fun}))}

        node, acc ->
          {node, acc}
      end)

    for {mod, _fun} = call <- acc, is_atom(mod) and not is_nil(mod), do: call
  end

  defp prepend(acc, calls), do: calls ++ acc

  defp setup_calls(names, locals, aliases, self) do
    for name <- List.wrap(names), call <- setup_call(name, locals, aliases, self), do: call
  end

  defp setup_call(name, locals, _aliases, _self) when is_atom(name),
    do: for(mod <- locals, do: {mod, name})

  defp setup_call({mod_ast, name}, _locals, aliases, self) when is_atom(name),
    do: [{expand(mod_ast, aliases, self), name}]

  defp setup_call(_name, _locals, _aliases, _self), do: []

  defp imports(ast, aliases, self) do
    {_ast, acc} =
      Macro.prewalk(ast, [], fn
        {:import, _, [mod_ast | _]} = node, acc -> {node, [expand(mod_ast, aliases, self) | acc]}
        node, acc -> {node, acc}
      end)

    acc |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  # Short name => module, for `alias A.B`, `alias A.B, as: C` and `alias A.{B, C}`.
  defp aliases(ast, self) do
    {_ast, acc} =
      Macro.prewalk(ast, %{}, fn
        {:alias, _, [{:__aliases__, _, parts}]} = node, acc ->
          {node, Map.put(acc, List.last(parts), concat(parts, self))}

        {:alias, _, [{:__aliases__, _, parts}, [as: {:__aliases__, _, [as]}]]} = node, acc ->
          {node, Map.put(acc, as, concat(parts, self))}

        {:alias, _, [{{:., _, [{:__aliases__, _, base}, :{}]}, _, leaves}]} = node, acc ->
          {node,
           Enum.reduce(leaves, acc, fn
             {:__aliases__, _, leaf}, acc ->
               Map.put(acc, List.last(leaf), concat(base ++ leaf, self))

             _leaf, acc ->
               acc
           end)}

        node, acc ->
          {node, acc}
      end)

    acc
  end

  defp expand(mod, _aliases, _self) when is_atom(mod), do: mod
  defp expand({:__MODULE__, _, _}, _aliases, self), do: self

  defp expand({:__aliases__, _, [head | rest] = parts}, aliases, self) do
    case Map.fetch(aliases, head) do
      {:ok, mod} when is_atom(mod) and not is_nil(mod) -> Module.concat([mod | rest])
      _not_aliased -> concat(parts, self)
    end
  end

  defp expand(_mod_ast, _aliases, _self), do: nil

  # `__MODULE__.X` resolves against the enclosing module; other runtime parts do not resolve.
  defp concat([{:__MODULE__, _, _} | rest], self) when not is_nil(self),
    do: concat([self | rest], nil)

  defp concat(parts, _self), do: if(Enum.all?(parts, &is_atom/1), do: Module.concat(parts))
end
