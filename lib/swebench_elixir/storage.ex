defmodule SwebenchElixir.Storage do
  @moduledoc """
  Write and read `RunRecord`s. v1 storage is JSON files on disk under
  `results/<run_id>/record.json`, plus a sweep manifest file. Later this
  swaps to Ecto + SQLite (§8.5 of the project plan) by changing the
  backend; the public functions here stay the same.
  """

  alias SwebenchElixir.RunRecord

  @doc """
  Root directory for all results. Override via `:swebench_elixir, :results_dir`.
  """
  @spec root() :: Path.t()
  def root do
    Application.get_env(:swebench_elixir, :results_dir, Path.expand("results"))
  end

  @doc "Write a single record. Returns its on-disk path."
  @spec save(RunRecord.t(), Path.t() | nil) :: {:ok, Path.t()} | {:error, term()}
  def save(%RunRecord{} = record, root_dir \\ nil) do
    root_dir = root_dir || root()
    dir = Path.join([root_dir, record.run_id])
    File.mkdir_p!(dir)
    path = Path.join(dir, "record.json")

    case Jason.encode(RunRecord.to_json_map(record), pretty: true) do
      {:ok, json} ->
        case File.write(path, json) do
          :ok -> {:ok, path}
          err -> err
        end

      err ->
        err
    end
  end

  @doc "Read a saved record back into a plain map (round-trip into a struct is
  out of scope for v1; rehydrate from the map as needed)."
  @spec load(Path.t()) :: {:ok, map()} | {:error, term()}
  def load(path) do
    with {:ok, bin} <- File.read(path),
         {:ok, map} <- Jason.decode(bin) do
      {:ok, map}
    end
  end

  @doc """
  Write a sweep manifest: a JSON file describing a batch of runs, written
  alongside the individual records. Useful for the leaderboard ingest step.
  """
  @spec save_manifest(map(), Path.t() | nil) :: {:ok, Path.t()} | {:error, term()}
  def save_manifest(manifest, root_dir \\ nil) when is_map(manifest) do
    root_dir = root_dir || root()
    File.mkdir_p!(root_dir)

    sweep_id =
      Map.get(manifest, "sweep_id") || Map.get(manifest, :sweep_id) || RunRecord.new_run_id()

    path = Path.join(root_dir, "sweep-#{sweep_id}.json")

    with {:ok, json} <- Jason.encode(manifest, pretty: true),
         :ok <- File.write(path, json) do
      {:ok, path}
    end
  end
end
