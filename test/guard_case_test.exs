defmodule ScopedEnv.Guard.CaseTest do
  use ExUnit.Case, async: true

  alias ScopedEnv.Guard.Case

  @moduletag :tmp_dir

  defp write!(dir, name, source) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, source)
    path
  end

  defp async_test!(dir, name, body \\ "") do
    write!(dir, name, """
    defmodule #{Macro.camelize(Path.basename(name, ".exs"))} do
      use ExUnit.Case, async: true
    #{body}
    end
    """)
  end

  defp serial_test!(dir, name, comment \\ nil) do
    write!(dir, name, """
    defmodule #{Macro.camelize(Path.basename(name, ".exs"))} do
      #{comment}
      use ExUnit.Case, async: false
    end
    """)
  end

  describe "unlisted_serial/1" do
    test "a serial file passes when seeded or commented, and fails otherwise", %{tmp_dir: dir} do
      seeded = serial_test!(dir, "seeded_test.exs")

      commented =
        serial_test!(dir, "commented_test.exs", "# async: false -- Logger level is global.")

      bare = serial_test!(dir, "bare_test.exs")
      default = write!(dir, "default_test.exs", "defmodule D do\n  use ExUnit.Case\nend\n")
      async = async_test!(dir, "async_test.exs")

      assert [bare_message, default_message] =
               Case.unlisted_serial(
                 tests: [seeded, commented, bare, default, async],
                 serial_seed: [seeded]
               )

      assert bare_message =~ "#{bare}: not `async: true`"
      assert default_message =~ "#{default}: not `async: true`"
    end

    test "the seed may be a file, one path per line, with comment lines", %{tmp_dir: dir} do
      seeded = serial_test!(dir, "seeded_test.exs")
      seed = write!(dir, "serial_files.txt", "# serial today\n#{seeded}\n\n")

      assert Case.unlisted_serial(tests: [seeded], serial_seed: seed) == []
    end
  end

  describe "stale_seed/1" do
    test "a seed entry that is gone or now async must be deleted", %{tmp_dir: dir} do
      serial = serial_test!(dir, "serial_test.exs")
      async = async_test!(dir, "async_test.exs")
      gone = Path.join(dir, "gone_test.exs")
      seed = write!(dir, "serial_files.txt", Enum.join([serial, async, gone], "\n"))

      assert Case.stale_seed(serial_seed: seed) == [
               "#{async}: now async; delete it from #{seed}",
               "#{gone}: gone; delete it from #{seed}"
             ]

      assert Case.stale_seed(serial_seed: [gone]) == [
               "#{gone}: gone; delete it from :serial_seed"
             ]
    end
  end

  describe "async_writes/1" do
    test "a direct write in an async file fails unless the file is allowed", %{tmp_dir: dir} do
      writes = async_test!(dir, "writes_test.exs", ~s|  test "x", do: System.put_env("A", "1")|)

      assert [message] = Case.async_writes(tests: [writes], helpers: [])
      assert message =~ "#{writes}: `System.put_env` in an async file"

      assert Case.async_writes(tests: [writes], helpers: [], global_write_allow: [writes]) == []
    end

    test "a write made inside a helper is seen however the async file reaches it", %{
      tmp_dir: dir
    } do
      helper =
        write!(dir, "support/env_helpers.ex", """
        defmodule MyApp.EnvHelpers do
          alias MyApp.EnvHelpers.Inner

          def put!(value), do: Inner.put!(value)

          def put_with_rescue!(value) do
            Application.put_env(:my_app, :key, value)
          rescue
            _ -> :error
          end

          def stub_network!(_context), do: put!(:off)

          defmacro put_at_compile!(value) do
            quote do: Application.put_env(:my_app, :key, unquote(value))
          end

          def reads, do: Mix.shell().info("only reads the shell")

          defmodule Inner do
            def put!(value), do: __MODULE__.raw!(value)
            def raw!(value), do: :persistent_term.put(:key, value)
          end
        end
        """)

      template =
        write!(dir, "support/data_case.ex", """
        defmodule MyApp.DataCase do
          use ExUnit.CaseTemplate

          using do
            quote do
              import MyApp.EnvHelpers
            end
          end

          setup do
            :telemetry.attach("x", [:x], fn _, _, _, _ -> :ok end, nil)
            :ok
          end
        end
        """)

      calls =
        async_test!(dir, "calls_test.exs", """
          alias MyApp.EnvHelpers, as: H
          test "x", do: H.put!(1)
        """)

      rescues =
        async_test!(
          dir,
          "rescues_test.exs",
          ~s|  test "x", do: MyApp.EnvHelpers.put_with_rescue!(1)|
        )

      macro =
        async_test!(
          dir,
          "macro_test.exs",
          "  require MyApp.EnvHelpers\n  MyApp.EnvHelpers.put_at_compile!(1)"
        )

      named =
        async_test!(dir, "named_test.exs", "  import MyApp.EnvHelpers\n  setup :stub_network!")

      listed = async_test!(dir, "listed_test.exs", "  setup [{MyApp.EnvHelpers, :stub_network!}]")

      used =
        write!(dir, "used_test.exs", """
        defmodule UsedTest do
          use MyApp.DataCase, async: true
        end
        """)

      imported =
        write!(dir, "imported_test.exs", """
        defmodule ImportedTest do
          use ExUnit.Case, async: true
          use MyApp.DataCase
          test "x", do: put!(1)
        end
        """)

      reads = async_test!(dir, "reads_test.exs", ~s|  test "x", do: MyApp.EnvHelpers.reads()|)
      serial = write!(dir, "serial_test.exs", "defmodule S do\n  use MyApp.DataCase\nend\n")

      messages =
        Case.async_writes(
          tests: [calls, rescues, macro, named, listed, used, imported, reads, serial],
          helpers: [helper, template]
        )

      assert Enum.sort(messages) ==
               Enum.sort([
                 "#{calls}: calls MyApp.EnvHelpers.put!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{rescues}: calls MyApp.EnvHelpers.put_with_rescue!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{macro}: calls MyApp.EnvHelpers.put_at_compile!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{named}: calls MyApp.EnvHelpers.stub_network!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{listed}: calls MyApp.EnvHelpers.stub_network!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{used}: calls use MyApp.DataCase, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{imported}: calls use MyApp.DataCase, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{imported}: calls MyApp.EnvHelpers.put!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial"
               ])
    end
  end

  describe "stale_global_write_allow/1" do
    test "an allowed file that is gone, serial, or writes nothing must be deleted", %{
      tmp_dir: dir
    } do
      helper =
        write!(
          dir,
          "support/h.ex",
          "defmodule H do\n  def w, do: Logger.configure(level: :info)\nend\n"
        )

      direct =
        async_test!(dir, "direct_test.exs", ~s|  test "x", do: Logger.configure(level: :info)|)

      via_helper = async_test!(dir, "via_test.exs", ~s|  test "x", do: H.w()|)
      clean = async_test!(dir, "clean_test.exs")

      serial =
        write!(
          dir,
          "serial_test.exs",
          "defmodule S do\n  use ExUnit.Case\n  test \"x\", do: H.w()\nend\n"
        )

      gone = Path.join(dir, "gone_test.exs")

      assert Case.stale_global_write_allow(
               helpers: [helper],
               global_write_allow: [direct, via_helper, clean, serial, gone]
             ) == [
               "#{clean}: no longer an async file that writes node-global state; delete it from :global_write_allow",
               "#{serial}: no longer an async file that writes node-global state; delete it from :global_write_allow",
               "#{gone}: no longer an async file that writes node-global state; delete it from :global_write_allow"
             ]
    end
  end

  describe "helper_write_allow" do
    test "an async file may call an allowed writer; an entry that no longer writes must go", %{
      tmp_dir: dir
    } do
      helper =
        write!(dir, "support/h.ex", """
        defmodule H do
          def cached, do: private()
          def other, do: Process.register(self(), :x)
          def clean, do: :ok
          defp private, do: :persistent_term.put(:k, 1)
        end
        """)

      calls = async_test!(dir, "calls_test.exs", ~s|  test "x", do: {H.cached(), H.other()}|)
      allow = %{{H, :cached} => "a memoised cache", {H, :clean} => "used to write"}
      opts = [tests: [calls], helpers: [helper], helper_write_allow: allow]

      assert [message] = Case.async_writes(opts)
      assert message =~ "#{calls}: calls H.other, which writes"

      assert Case.stale_helper_write_allow(opts) == [
               "H.clean: no longer writes node-global state except through another allowed entry; delete {H, :clean} from :helper_write_allow"
             ]
    end

    test "a file that only calls allowed writers is a stale global-write entry", %{tmp_dir: dir} do
      helper =
        write!(
          dir,
          "support/h.ex",
          "defmodule H do\n  def cached, do: :persistent_term.put(:k, 1)\nend\n"
        )

      calls = async_test!(dir, "calls_test.exs", ~s|  test "x", do: H.cached()|)

      assert [_stale] =
               Case.stale_global_write_allow(
                 helpers: [helper],
                 global_write_allow: [calls],
                 helper_write_allow: %{{H, :cached} => "a memoised cache"}
               )
    end

    test "an allowed private writer stops the write reaching its callers", %{tmp_dir: dir} do
      helper =
        write!(dir, "support/schema.ex", """
        defmodule MyApp.Schema do
          def assert_valid(x), do: validate(x)
          def validate(x), do: {cached(), x}
          def spec, do: cached()
          def other, do: Process.register(self(), :x)
          defp cached, do: :persistent_term.put(:schema, 1)
        end
        """)

      calls =
        async_test!(dir, "calls_test.exs", """
          alias MyApp.Schema
          test "x", do: {Schema.assert_valid(1), Schema.validate(1), Schema.spec(), Schema.other()}
        """)

      allow = %{{MyApp.Schema, :cached} => "memoises one value for every test"}
      opts = [tests: [calls], helpers: [helper], helper_write_allow: allow]

      assert [message] = Case.async_writes(opts)
      assert message =~ "#{calls}: calls MyApp.Schema.other, which writes"
      assert Case.stale_helper_write_allow(opts) == []
    end

    test "a private entry that no longer writes, or writes only through another entry, must go",
         %{tmp_dir: dir} do
      helper =
        write!(dir, "support/schema.ex", """
        defmodule MyApp.Schema do
          def spec, do: cached()
          def validate(x), do: {spec(), x}
          defp cached, do: :persistent_term.put(:schema, 1)
          defp was_cached, do: :ok
        end
        """)

      allow = %{
        {MyApp.Schema, :cached} => "memoises one value",
        {MyApp.Schema, :was_cached} => "used to memoise",
        {MyApp.Schema, :validate} => "reaches the cache only through cached/0"
      }

      assert Case.stale_helper_write_allow(helpers: [helper], helper_write_allow: allow) == [
               "MyApp.Schema.validate: no longer writes node-global state except through another allowed entry; delete {MyApp.Schema, :validate} from :helper_write_allow",
               "MyApp.Schema.was_cached: no longer writes node-global state except through another allowed entry; delete {MyApp.Schema, :was_cached} from :helper_write_allow"
             ]
    end
  end

  describe "aliases" do
    test "a needle or a declared writer is seen through alias, alias as and alias braces", %{
      tmp_dir: dir
    } do
      direct =
        async_test!(dir, "direct_test.exs", """
          alias Ecto.Adapters.SQL.Sandbox, as: DB
          setup do: DB.mode(MyApp.Repo, :manual)
        """)

      braces =
        async_test!(dir, "braces_test.exs", """
          alias MyApp.{Faults, Other}
          test "x", do: {Faults.arm(:point, :raise), Other.ok()}
        """)

      renamed =
        async_test!(dir, "renamed_test.exs", """
          alias MyApp.Faults, as: F
          test "x", do: F.disarm_all()
        """)

      plain =
        async_test!(dir, "plain_test.exs", """
          alias MyApp.Faults
          test "x", do: Faults.arm(:point, :raise)
        """)

      imported =
        async_test!(dir, "imported_test.exs", """
          import MyApp.Faults
          test "x", do: arm(:point, :raise)
        """)

      unrelated =
        async_test!(dir, "unrelated_test.exs", """
          alias Other.Faults
          test "x", do: Faults.arm(:point, :raise)
        """)

      helper =
        write!(dir, "support/fault_helpers.ex", """
        defmodule MyApp.FaultHelpers do
          alias MyApp.Faults, as: F
          def kill_next!, do: F.arm(:point, :kill)
        end
        """)

      via_helper =
        async_test!(
          dir,
          "via_helper_test.exs",
          ~s|  test "x", do: MyApp.FaultHelpers.kill_next!()|
        )

      messages =
        Case.async_writes(
          tests: [direct, braces, renamed, plain, imported, unrelated, via_helper],
          helpers: [helper],
          global_writers: [{MyApp.Faults, :arm}, {MyApp.Faults, :disarm_all}]
        )

      assert Enum.sort(messages) ==
               Enum.sort([
                 "#{direct}: `Sandbox.mode` in an async file; use nothing: async tests already run in manual mode",
                 "#{braces}: calls MyApp.Faults.arm, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{renamed}: calls MyApp.Faults.disarm_all, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{plain}: calls MyApp.Faults.arm, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{imported}: calls MyApp.Faults.arm, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial",
                 "#{via_helper}: calls MyApp.FaultHelpers.kill_next!, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial"
               ])
    end
  end

  describe "global_writer_paths" do
    test "a library function that reaches a declared writer, in its file or another, is a writer",
         %{tmp_dir: dir} do
      write!(dir, "lib/my_app/showcase.ex", """
      defmodule MyApp.Showcase do
        alias MyApp.Faults

        @doc "Mentions Faults.arm without calling it."
        def target, do: :point
        def arm_timeout, do: Faults.arm(:timeout, :raise, skip: 1)
        def time_out_after_lookups, do: arm_timeout()
        def cache!, do: :persistent_term.put(:showcase, 1)
      end
      """)

      write!(dir, "lib/my_app/demo.ex", """
      defmodule MyApp.Demo do
        alias MyApp.Showcase, as: S
        def break_everything, do: S.time_out_after_lookups()
      end
      """)

      wrapper =
        async_test!(dir, "wrapper_test.exs", ~s|  test "x", do: MyApp.Demo.break_everything()|)

      clean =
        async_test!(dir, "clean_test.exs", """
          alias MyApp.Showcase
          test "x", do: {Showcase.target(), Showcase.cache!()}
        """)

      opts =
        Case.config(
          tests: [wrapper, clean],
          helpers: [],
          global_writers: [{MyApp.Faults, :arm}],
          global_writer_paths: [Path.join(dir, "lib/**/*.ex")]
        )

      assert Case.async_writes(opts) == [
               "#{wrapper}: calls MyApp.Demo.break_everything, which writes node-global state; scope it with ScopedEnv.Test, or keep the file serial"
             ]
    end
  end
end
