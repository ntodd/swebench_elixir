defmodule SwebenchElixir.Toolchain do
  @moduledoc """
  Per-fixture Elixir/OTP pinning via [mise](https://mise.jdx.dev).

  Different source repos target different toolchains (see
  `priv/source_repos.json`): Plug validates under Elixir 1.19 / OTP 28, Bandit
  under 1.18.1 / OTP 27.2, and so on. The host only has whichever `mix` is on
  `PATH`, so without pinning a fixture silently validates under the wrong
  compiler — and some dep lockfiles won't even compile under the wrong Elixir
  (Bandit's `credo ~> 1.0` fails on 1.19's stricter regexes).

  We pin per fixture by dropping a `.tool-versions` into the prepared `repo/`
  (it travels with the tree when the grader/derive copy it to a tmp workdir)
  and routing subprocess `mix` calls through the mise *shim*, which reads that
  file from the working directory. Because callers isolate `HOME` for cache
  hygiene — which would hide mise's own installs — we also point
  `MISE_DATA_DIR`/`MISE_CONFIG_DIR` back at the real user dirs.

  All of this is a no-op when mise isn't installed: no `.tool-versions` is
  written and the env is returned untouched, so the host's default `mix` runs
  exactly as before.
  """

  @doc """
  Write a `.tool-versions` into `repo_dir` pinning the given Elixir/OTP
  versions. No-op (returns `:ok`) when mise isn't installed or versions are
  missing.
  """
  def write_tool_versions!(repo_dir, elixir_version, otp_version)
      when is_binary(elixir_version) and is_binary(otp_version) do
    if shims_dir() do
      File.write!(
        Path.join(repo_dir, ".tool-versions"),
        tool_versions_contents(elixir_version, otp_version)
      )
    end

    :ok
  end

  def write_tool_versions!(_repo_dir, _elixir_version, _otp_version), do: :ok

  @doc """
  Render `.tool-versions` contents. The Elixir line carries the OTP-major
  suffix mise uses to disambiguate prebuilt Elixir releases (e.g.
  `1.18.1-otp-27`).
  """
  def tool_versions_contents(elixir_version, otp_version) do
    otp_major = otp_version |> String.split(".") |> hd()

    """
    erlang #{otp_version}
    elixir #{elixir_version}-otp-#{otp_major}
    """
  end

  @doc """
  Augment a `System.cmd/3` env keyword list so `mix`/`elixir` resolve the
  pinned version from the working directory's `.tool-versions`. Prepends the
  mise shims dir to `PATH` and restores `MISE_DATA_DIR`/`MISE_CONFIG_DIR` (in
  case the caller isolated `HOME`). Returns `env` unchanged when mise isn't
  installed.
  """
  def with_mise(env) when is_list(env) do
    case shims_dir() do
      nil ->
        env

      shims ->
        existing_path = env_value(env, "PATH") || System.get_env("PATH") || ""

        env
        |> put_env("PATH", shims <> ":" <> existing_path)
        |> put_env("MISE_DATA_DIR", data_dir())
        |> put_env("MISE_CONFIG_DIR", config_dir())
    end
  end

  defp put_env(env, key, value), do: List.keystore(env, key, 0, {key, value})

  defp env_value(env, key) do
    case List.keyfind(env, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  defp shims_dir do
    dir = Path.join(data_dir(), "shims")
    if File.dir?(dir), do: dir, else: nil
  end

  defp data_dir do
    System.get_env("MISE_DATA_DIR") ||
      case System.get_env("XDG_DATA_HOME") do
        nil -> Path.join([home(), ".local", "share", "mise"])
        xdg -> Path.join(xdg, "mise")
      end
  end

  defp config_dir do
    System.get_env("MISE_CONFIG_DIR") ||
      case System.get_env("XDG_CONFIG_HOME") do
        nil -> Path.join([home(), ".config", "mise"])
        xdg -> Path.join(xdg, "mise")
      end
  end

  defp home, do: System.user_home!() || System.get_env("HOME") || "."
end
