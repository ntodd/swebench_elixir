defmodule SwebenchElixir.SourceReposTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.SourceRepos

  @registry %{
    "elixir-plug/plug" => %{"otp" => "28.3.2", "elixir" => "1.19.5", "services" => []},
    "elixir-ecto/ecto" => %{"otp" => "27.0", "elixir" => "1.17.0", "services" => ["postgres:15"]}
  }

  describe "get/2" do
    test "returns the registered entry with defaults filled in" do
      entry = SourceRepos.get("elixir-plug/plug", @registry)
      assert entry.otp == "28.3.2"
      assert entry.elixir == "1.19.5"
      assert entry.services == []
      assert entry.source_root == "lib/"
      assert entry.test_root == "test/"
    end

    test "an unknown repo returns nil" do
      assert SourceRepos.get("who/dis", @registry) == nil
    end
  end

  describe "service_backed?/2" do
    test "true when the repo declares external services" do
      assert SourceRepos.service_backed?("elixir-ecto/ecto", @registry)
    end

    test "false for a service-free repo" do
      refute SourceRepos.service_backed?("elixir-plug/plug", @registry)
    end

    test "false for an unknown repo" do
      refute SourceRepos.service_backed?("who/dis", @registry)
    end
  end

  test "the shipped registry loads and includes plug" do
    entry = SourceRepos.get("elixir-plug/plug")
    assert entry.otp != nil and entry.elixir != nil
  end
end
