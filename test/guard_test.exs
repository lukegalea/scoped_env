defmodule ScopedEnv.GuardTest do
  use ExUnit.Case, async: true

  alias ScopedEnv.Guard

  @moduletag :tmp_dir

  defp write!(dir, name, source) do
    path = Path.join(dir, name)
    File.write!(path, source)
    path
  end

  test "an async file that writes global state is refused; comments, serial files and allowed paths are not",
       %{tmp_dir: dir} do
    bad =
      write!(dir, "bad_test.exs", """
      defmodule BadTest do
        use ExUnit.Case, async: true
        # Application.put_env in a comment is fine
        test "x", do: Application.put_env(:a, :b, 1)
      end
      """)

    serial =
      write!(dir, "serial_test.exs", """
      defmodule SerialTest do
        use ExUnit.Case, async: false
        test "x", do: Application.put_env(:a, :b, 1)
      end
      """)

    allowed =
      write!(dir, "allowed_test.exs", """
      defmodule AllowedTest do
        use ExUnit.Case, async: true
        test "x", do: :telemetry.attach(:id, [:e], fn _, _, _, _ -> :ok end, nil)
      end
      """)

    assert Guard.global_writes([bad, serial, allowed], allow: [allowed]) == [
             "#{bad}: `Application.put_env` in an async file; use ScopedEnv.Test.put_env/3"
           ]
  end

  test "a serial file says why within the lines above async: false", %{tmp_dir: dir} do
    documented =
      write!(dir, "documented_test.exs", """
      defmodule DocumentedTest do
        # async: false -- Logger.configure is global.
        use ExUnit.Case, async: false
      end
      """)

    bare =
      write!(dir, "bare_test.exs", """
      defmodule BareTest do
        use ExUnit.Case, async: false
      end
      """)

    assert [message] = Guard.undocumented_serial([documented, bare])
    assert message =~ "bare_test.exs: `async: false` needs a comment"
  end

  test "async?/1 reads the use line" do
    assert Guard.async?("use MyApp.DataCase, async: true")
    refute Guard.async?("use MyApp.DataCase, async: false")
    refute Guard.async?("use ExUnit.Case")
  end
end
