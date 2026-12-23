defmodule ScopedEnv.Guard.Helpers do
  @moduledoc """
  Which test helpers write node-global state, and which test files reach them.

  `ScopedEnv.Guard.global_writes/2` reads a test file's own lines, so a write made inside a helper
  module under `test/support` is invisible to it. This reads the helpers' syntax instead: a
  function writes when its body makes one of the calls `ScopedEnv.Guard.needles/0` lists, or calls
  a function that does. It follows:

    * `def`, `defp`, `defmacro`, `defmacrop` and `defdelegate`, including bodies with `rescue`,
      `catch`, `else` or `after`, in nested modules too, and defs (or modules) inside a block at
      module or file level, such as `if Code.ensure_loaded?(X) do ... end`. A `quote` at module
      level is code for another module and is read as the module's own code outside functions;
    * calls in the same module, through an alias, an `import` or `__MODULE__`;
    * calls by name: a literal module and a literal atom next to each other in a call's arguments
      count as a call of that function, so `apply(Mod, :fun, args)`, `:erpc.call(node, Mod, :fun,
      args)` and a helper of the same shape are seen; so is a capture, `&Mod.fun/1` or `&fun/1`;
    * `use Mod`: Mod's `__using__/1` and its code outside any function (an `ExUnit.CaseTemplate`'s
      `setup` and `using` blocks) count as `{Mod, :__using__}`, and the imports Mod makes are seen
      by the file that uses it;
    * `setup :name`, `setup [:name, {Mod, :name}]` and the same for `setup_all`.

  A call built at runtime (a module or function name held in a variable) is not seen. Arity is not
  read: a local call reaches every function of that name in the module, public or private.
  `Mix.shell/0` reads the shell, so only `Mix.shell/1` counts as a write.

  Plain file reads, no compilation.
  """

  @def_kinds [:def, :defp, :defmacro, :defmacrop]
  @def_like [:defmodule, :defdelegate | @def_kinds]

  defstruct writers: MapSet.new(),
            imports: %{},
            defs: [],
            direct: MapSet.new(),
            allow: %{},
            declared: []

  @typedoc """
  The helpers that write, and the modules each helper module imports. The other fields are what
  `stale_allow/1` needs.
  """
  @type t :: %__MODULE__{
          writers: MapSet.t({module(), atom()}),
          imports: %{module() => [module()]},
          defs: [tuple()],
          direct: MapSet.t({module(), atom()}),
          allow: %{{module(), term()} => {module(), atom()}},
          declared: [{module(), atom()}]
        }

  @doc """
  Reads the helper files among `paths`. Options:

    * `:allow` - `{module, fun}` entries that do not count as writing. They are taken out before a
      write spreads to callers, so allowing the one function that writes (public or private)
      clears every function that reaches the write only through it. An entry naming a private
      function covers only the private one: a public function of the same name in that module is
      still checked.
    * `:global_writers` - `{module, fun}` entries that write node-global state the needles do not
      name, such as a host's own `Faults.arm/3`. A call to one counts as a write, as a needle does.
    * `:global_writer_paths` - more files (a host's `lib/`) whose functions count as writers when
      they reach a `:global_writers` entry, across files. Only those entries count there, not the
      needles: library code writes node-global state for its own reasons (a boot-time cache), and
      a static read cannot tell that write from one a test makes.
  """
  @spec scan([Path.t()], keyword()) :: t()
  def scan(paths, opts \\ []) do
    declared = Keyword.get(opts, :global_writers, [])
    modules = Enum.flat_map(paths, &modules/1)
    helper_defs = Enum.flat_map(modules, & &1.defs)

    lib_defs =
      for path <- Keyword.get(opts, :global_writer_paths, []),
          module <- modules(path),
          def <- module.defs,
          do: def

    defs = helper_defs ++ lib_defs
    allow = Map.new(Keyword.get(opts, :allow, []), &{key(&1, defs), &1})
    allowed = Map.keys(allow)

    direct =
      MapSet.new(
        declared ++
          writes_directly(helper_defs, &(&1 in declared or needle(&1) != nil)) ++
          writes_directly(lib_defs, &(&1 in declared))
      )

    writing = spread(defs, MapSet.difference(direct, MapSet.new(allowed)), allowed)
    callable = MapSet.new(declared ++ for({mod, fun, true, _calls} <- defs, do: {mod, fun}))

    %__MODULE__{
      writers: MapSet.intersection(writing, callable),
      imports: Map.new(modules, &{&1.module, &1.imports}),
      defs: defs,
      direct: direct,
      allow: allow,
      declared: declared
    }
  end

  @doc """
  The `:allow` entries a scan does not need: an entry that writes nothing once the other entries
  are taken out, either because it no longer writes or because it writes only through another
  allowed entry, and an entry that names a function defined nowhere. Private functions count, so
  an entry naming one goes stale too.
  """
  @spec stale_allow(t()) :: [{module(), atom()}]
  def stale_allow(%__MODULE__{defs: defs, direct: direct, allow: allow} = scan) do
    for {key, entry} <- Enum.sort_by(allow, &elem(&1, 1)),
        others = allow |> Map.delete(key) |> Map.keys(),
        not has?(scan, key) or
          key not in spread(defs, MapSet.difference(direct, MapSet.new(others)), others),
        do: entry
  end

  @doc """
  The `:global_writers` entries defined nowhere: in none of the files scanned, and not exported by
  a module that loads. A renamed writer would otherwise leave the check for it checking nothing.
  """
  @spec missing_writers(t()) :: [{module(), atom()}]
  def missing_writers(%__MODULE__{declared: declared} = scan) do
    for writer <- declared, not has?(scan, writer), do: writer
  end

  @doc """
  Whether a `{module, fun}` entry (an `:allow` or `:global_writers` entry) is defined in a file the
  scan read, or exported by a module that loads.
  """
  @spec defined?(t(), {module(), atom()}) :: boolean()
  def defined?(%__MODULE__{allow: allow} = scan, entry) do
    key = Enum.find_value(allow, entry, fn {key, allowed} -> if allowed == entry, do: key end)
    has?(scan, key)
  end

  defp has?(%__MODULE__{defs: defs}, {mod, fun} = key) do
    Enum.any?(defs, fn {m, f, _public?, _calls} -> {m, f} == key end) or exported?(mod, fun)
  end

  defp exported?(mod, fun) when is_atom(fun) do
    macro = :"MACRO-#{fun}"

    Code.ensure_loaded?(mod) and
      Enum.any?(mod.module_info(:exports), fn {name, _arity} -> name in [fun, macro] end)
  end

  defp exported?(_mod, _private), do: false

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
  @spec needle({module(), term()}) :: {String.t(), String.t()} | nil
  def needle({_mod, fun}) when not is_atom(fun), do: nil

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
  def describe({mod, {:defp, fun}}), do: "#{inspect(mod)}.#{fun} (private)"
  def describe({mod, fun}), do: "#{inspect(mod)}.#{fun}"

  # A private function is keyed `{mod, {:defp, fun}}`, apart from a public one of the same name, so
  # an allow entry naming it leaves the public one checked.
  defp key({mod, fun} = entry, defs) do
    private = {mod, {:defp, fun}}

    if Enum.any?(defs, fn {m, f, _public?, _calls} -> {m, f} == private end),
      do: private,
      else: entry
  end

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

  defp modules_in(ast, outer) do
    {_defs, modules, _rest} = split(ast)
    Enum.flat_map(modules, &module(&1, outer))
  end

  defp module({:defmodule, _, [{:__aliases__, _, parts}, [do: body]]}, outer) do
    mod = if outer, do: Module.concat([outer | parts]), else: concat(parts, nil)
    aliases = aliases(body, mod)
    locals = [mod | imports(body, aliases, mod)]
    {def_nodes, modules, rest} = split(body)

    privates =
      for {kind, _, [head | _]} <- def_nodes, kind in [:defp, :defmacrop], do: fun_name(head)

    defs =
      for node <- def_nodes do
        {fun, public?, calls} = def_entry(node, locals, aliases, mod)

        {mod, if(public?, do: fun, else: {:defp, fun}), public?,
         with_private(calls, mod, privates)}
      end

    using =
      {mod, :__using__, true, with_private(calls(rest, locals, aliases, mod), mod, privates)}

    nested = Enum.flat_map(modules, &module(&1, mod))

    [%{module: mod, imports: tl(locals), defs: [using | defs]} | nested]
  end

  defp module(_defmodule, _outer), do: []

  defp def_entry({:defdelegate, _, [head, opts]}, _locals, aliases, self) do
    name = fun_name(head)

    case Keyword.keyword?(opts) && expand(Keyword.get(opts, :to), aliases, self) do
      to when is_atom(to) and not is_nil(to) and to != false ->
        {name, true, [{to, Keyword.get(opts, :as, name)}]}

      _runtime ->
        {name, true, []}
    end
  end

  defp def_entry({kind, _, [head, clauses]}, locals, aliases, self) do
    {fun_name(head), kind in [:def, :defmacro],
     calls(Keyword.values(clauses), locals, aliases, self)}
  end

  # A local call of a name the module defines privately reaches the private function too.
  defp with_private(calls, mod, privates) do
    Enum.flat_map(calls, fn
      {^mod, fun} = call -> if fun in privates, do: [call, {mod, {:defp, fun}}], else: [call]
      call -> [call]
    end)
  end

  # The defs and modules in `ast`, at its top level or inside a block there (`if`, `unless`,
  # `for`, `case`), and the rest: everything that holds neither. A `quote` is code for another
  # module, so it stays whole in the rest. A module attribute (`@spec arm(...)`, `@doc`) is read at
  # compile time and calls nothing at run time, so it is dropped.
  defp split(ast) do
    {defs, modules, rest} = split(ast, {[], [], []})
    {Enum.reverse(defs), Enum.reverse(modules), Enum.reverse(rest)}
  end

  defp split({:__block__, _, nodes}, acc), do: Enum.reduce(nodes, acc, &split/2)
  defp split({:defmodule, _, _} = node, {defs, modules, rest}), do: {defs, [node | modules], rest}

  defp split({kind, _, [head, body]} = node, {defs, modules, rest})
       when kind in [:defdelegate | @def_kinds] and is_list(body) do
    if is_atom(fun_name(head)),
      do: {[node | defs], modules, rest},
      else: {defs, modules, [node | rest]}
  end

  defp split({:quote, _, _} = node, {defs, modules, rest}), do: {defs, modules, [node | rest]}
  defp split({:@, _, _}, acc), do: acc

  defp split(node, {defs, modules, rest} = acc) do
    if holds_def?(node),
      do: Enum.reduce(children(node), acc, &split/2),
      else: {defs, modules, [node | rest]}
  end

  defp children({form, _, args}) when is_list(args), do: [form | args]
  defp children({left, right}), do: [left, right]
  defp children(list) when is_list(list), do: list
  defp children(_leaf), do: []

  defp holds_def?(ast) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn
        {:quote, _, _}, found? -> {:ok, found?}
        {kind, _, _} = node, _found? when kind in @def_like -> {node, true}
        node, found? -> {node, found?}
      end)

    found?
  end

  defp fun_name({:when, _, [head | _]}), do: fun_name(head)
  defp fun_name({name, _, _}), do: name

  # `{module, fun}` for every call in `ast`. A local call is `{m, fun}` for each module in
  # `locals` (the module itself and what it imports); `use Mod` is `{Mod, :__using__}`; a literal
  # module next to a literal atom among a call's arguments is `{Mod, atom}`.
  defp calls(ast, locals, aliases, self) do
    {_ast, acc} =
      Macro.prewalk(ast, [], fn node, acc ->
        {node, prepend(acc, call(node, locals, aliases, self) ++ by_name(node, aliases, self))}
      end)

    for {mod, _fun} = call <- acc, is_atom(mod) and not is_nil(mod), do: call
  end

  defp call({:use, _, [mod_ast | _]}, _locals, aliases, self),
    do: [{expand(mod_ast, aliases, self), :__using__}]

  defp call({setup, _, [names]}, locals, aliases, self) when setup in [:setup, :setup_all],
    do: setup_calls(names, locals, aliases, self)

  defp call({{:., _, [{:__aliases__, _, [:Mix]}, :shell]}, _, []}, _locals, _aliases, _self),
    do: []

  defp call({{:., _, [mod_ast, fun]}, _, _}, _locals, aliases, self) when is_atom(fun),
    do: [{expand(mod_ast, aliases, self), fun}]

  defp call({:&, _, [{:/, _, [{fun, _, context}, arity]}]}, locals, _aliases, _self)
       when is_atom(fun) and is_atom(context) and is_integer(arity),
       do: for(mod <- locals, do: {mod, fun})

  defp call({fun, _, args}, locals, _aliases, _self) when is_atom(fun) and is_list(args),
    do: for(mod <- locals, do: {mod, fun})

  defp call(_node, _locals, _aliases, _self), do: []

  # `apply(Mod, :fun, args)`, `:erpc.call(node, Mod, :fun, args)` and helpers of that shape. The
  # dot of a remote call, `Mod.fun`, is `{:., _, [Mod, :fun]}` and is a call only when applied.
  defp by_name({form, _, [_, _ | _] = args}, aliases, self) when form != :. do
    for [{tag, _, _} = mod_ast, fun] <- Enum.chunk_every(args, 2, 1, :discard),
        tag in [:__aliases__, :__MODULE__] and is_atom(fun) and not is_boolean(fun) and
          not is_nil(fun),
        do: {expand(mod_ast, aliases, self), fun}
  end

  defp by_name(_node, _aliases, _self), do: []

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
