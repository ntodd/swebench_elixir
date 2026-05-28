defmodule SwebenchElixir.PatchSplitTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.PatchSplit

  @diff """
  diff --git a/lib/plug/conn.ex b/lib/plug/conn.ex
  index 1111..2222 100644
  --- a/lib/plug/conn.ex
  +++ b/lib/plug/conn.ex
  @@ -10,3 +10,4 @@ defmodule Plug.Conn do
     def foo, do: :ok
  +  def bar, do: :ok
  diff --git a/test/plug/conn_test.exs b/test/plug/conn_test.exs
  index 3333..4444 100644
  --- a/test/plug/conn_test.exs
  +++ b/test/plug/conn_test.exs
  @@ -5,2 +5,5 @@ defmodule Plug.ConnTest do
  +  test "bar" do
  +    assert Plug.Conn.bar() == :ok
  +  end
  diff --git a/CHANGELOG.md b/CHANGELOG.md
  index 5555..6666 100644
  --- a/CHANGELOG.md
  +++ b/CHANGELOG.md
  @@ -1,1 +1,2 @@
  +## changes
  """

  describe "split/2" do
    test "routes lib/ sections to gold and test/ sections to test" do
      %{gold: gold, test: test} = PatchSplit.split(@diff)

      assert gold =~ "diff --git a/lib/plug/conn.ex"
      assert gold =~ "def bar, do: :ok"
      refute gold =~ "conn_test.exs"
      refute gold =~ "CHANGELOG"

      assert test =~ "diff --git a/test/plug/conn_test.exs"
      assert test =~ ~s(test "bar" do)
      refute test =~ "lib/plug/conn.ex"
    end

    test "non lib/ or test/ sections land in :other, not gold or test" do
      %{gold: gold, test: test, other: other} = PatchSplit.split(@diff)
      assert other =~ "CHANGELOG.md"
      refute gold =~ "CHANGELOG"
      refute test =~ "CHANGELOG"
    end

    test "each non-empty section is a well-formed patch beginning with 'diff --git'" do
      %{gold: gold, test: test} = PatchSplit.split(@diff)
      assert String.starts_with?(gold, "diff --git")
      assert String.starts_with?(test, "diff --git")
      assert String.ends_with?(gold, "\n")
    end

    test "empty input yields empty sections" do
      assert %{gold: "", test: "", other: ""} = PatchSplit.split("")
    end

    test "changed_paths/1 lists every file touched by a patch" do
      assert PatchSplit.changed_paths(@diff) == [
               "lib/plug/conn.ex",
               "test/plug/conn_test.exs",
               "CHANGELOG.md"
             ]

      assert PatchSplit.changed_paths("") == []
    end

    test "honors custom roots" do
      diff = """
      diff --git a/src/a.ex b/src/a.ex
      @@ -1 +1 @@
      +x
      """

      assert %{gold: gold} = PatchSplit.split(diff, source_root: "src/")
      assert gold =~ "src/a.ex"
    end
  end
end
