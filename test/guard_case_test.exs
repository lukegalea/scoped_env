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
               "H.clean: no longer writes node-global state; delete {H, :clean} from :helper_write_allow"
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
  end
end
