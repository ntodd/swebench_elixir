defmodule SwebenchElixir.TestOutputTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.TestOutput

  @output """
  Running ExUnit with seed: 12345

    1) test put_resp_cookie/4 with sign: true and max_age: nil (Plug.ConnTest)
       test/plug/conn_test.exs:1218
       ** (RuntimeError) max_age cannot be nil
       stacktrace:
         (plug) lib/plug/conn.ex:42: Plug.Conn.put_resp_cookie/4

    2) test serves the file (Plug.StaticTest)
       test/plug/static_test.exs:25
       Assertion with == failed

  Finished in 0.2 seconds
  2 tests, 2 failures
  """

  describe "failures/1" do
    test "extracts each failing test's name, file, and line" do
      assert TestOutput.failures(@output) == [
               %{
                 name: "put_resp_cookie/4 with sign: true and max_age: nil",
                 file: "test/plug/conn_test.exs",
                 line: 1218
               },
               %{name: "serves the file", file: "test/plug/static_test.exs", line: 25}
             ]
    end

    test "strips the 'test ' prefix and the trailing module from the name" do
      [%{name: name} | _] = TestOutput.failures(@output)
      refute String.starts_with?(name, "test ")
      refute name =~ "Plug.ConnTest"
    end

    test "returns [] when there are no failures" do
      assert TestOutput.failures("3 tests, 0 failures\n") == []
    end

    test "handles doctest failures" do
      out = """
        1) doctest Plug.Conn.foo/1 (1) (Plug.ConnTest)
           test/plug/conn_test.exs:7
           Doctest failed
      """

      assert [%{name: name, file: "test/plug/conn_test.exs", line: 7}] = TestOutput.failures(out)
      assert name =~ "Plug.Conn.foo/1"
    end
  end

  describe "fail_to_pass/2" do
    test "keeps tests that fail without the fix but pass with it" do
      a = %{name: "a", file: "t.exs", line: 1}
      b = %{name: "b", file: "t.exs", line: 9}

      # `a` regresses without the fix and passes with it; `b` fails either way
      # (flaky / unrelated) so it is not a clean FAIL_TO_PASS.
      assert TestOutput.fail_to_pass([a, b], [b]) == [a]
    end

    test "returns [] when nothing newly passes" do
      a = %{name: "a", file: "t.exs", line: 1}
      assert TestOutput.fail_to_pass([a], [a]) == []
    end
  end
end
