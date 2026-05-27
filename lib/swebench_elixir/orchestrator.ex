defmodule SwebenchElixir.Orchestrator do
  @moduledoc """
  Drives the harness → grader → storage pipeline over a batch of
  (instance, model) pairs using `Task.async_stream`.

  The orchestrator does not know about Pi, Docker, or vLLM; it speaks only
  to the `Harness` behaviour and the `Grader`. Swapping harness adapters is
  a config change.
  """

  alias SwebenchElixir.{Grade, Grader, RunConfig, RunRecord, Storage}

  require Logger

  @default_concurrency 4
  @default_per_run_timeout_ms 30 * 60 * 1_000

  @type sweep_opts :: [
          harness: module(),
          concurrency: pos_integer(),
          per_run_timeout_ms: pos_integer(),
          results_root: Path.t() | nil,
          run_config_overrides: map(),
          on_record: (RunRecord.t() -> any())
        ]

  @doc """
  Run every (instance, model) pair through the configured harness and grader,
  persisting one `RunRecord` per pair.

  Returns the list of records (in completion order). Records for runs that
  errored out carry `result: nil` / `grade: nil` and an `error` field.
  """
  @spec run_sweep([SwebenchElixir.Instance.t()], [SwebenchElixir.ModelConfig.t()], sweep_opts()) ::
          {:ok, [RunRecord.t()]}
  def run_sweep(instances, models, opts \\ []) do
    harness = Keyword.fetch!(opts, :harness)
    concurrency = Keyword.get(opts, :concurrency, @default_concurrency)
    timeout_ms = Keyword.get(opts, :per_run_timeout_ms, @default_per_run_timeout_ms)
    results_root = Keyword.get(opts, :results_root)
    run_config_overrides = Keyword.get(opts, :run_config_overrides, %{})
    on_record = Keyword.get(opts, :on_record, fn _ -> :ok end)

    pairs = for i <- instances, m <- models, do: {i, m}

    sweep_id = RunRecord.new_run_id()

    {:ok, _manifest_path} =
      Storage.save_manifest(
        %{
          "sweep_id" => sweep_id,
          "harness" => harness.identifier(),
          "started_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "instances" => Enum.map(instances, & &1.instance_id),
          "models" => Enum.map(models, & &1.model_id),
          "concurrency" => concurrency
        },
        results_root
      )

    records =
      pairs
      |> Task.async_stream(
        fn {instance, model} ->
          execute_one(harness, instance, model, run_config_overrides, results_root, on_record)
        end,
        max_concurrency: concurrency,
        timeout: timeout_ms,
        on_timeout: :kill_task,
        ordered: false
      )
      |> Enum.map(fn
        {:ok, record} ->
          record

        {:exit, reason} ->
          %RunRecord{
            run_id: RunRecord.new_run_id(),
            instance_id: "<unknown>",
            harness: harness.identifier(),
            model: nil,
            result: nil,
            grade: nil,
            started_at: nil,
            finished_at: DateTime.utc_now(),
            error: {:orchestrator_exit, reason}
          }
      end)

    {:ok, records}
  end

  defp execute_one(harness, instance, model, run_config_overrides, results_root, on_record) do
    run_id = RunRecord.new_run_id()
    started_at = DateTime.utc_now()

    workdir =
      Path.join(System.tmp_dir!(), "swebench-orch-#{instance.instance_id}-#{run_id}")

    run_config_attrs =
      Map.merge(%{workdir: workdir}, normalize_overrides(run_config_overrides))

    run_config = RunConfig.new(run_config_attrs)

    {result, grade, error} =
      try do
        case harness.run(instance, model, run_config) do
          {:ok, result} ->
            grade = Grader.grade(instance, result)
            {result, grade, nil}

          {:error, reason} ->
            {nil, %Grade{resolved: false, error: reason}, reason}
        end
      rescue
        e -> {nil, %Grade{resolved: false, error: Exception.message(e)}, e}
      end

    record = %RunRecord{
      run_id: run_id,
      instance_id: instance.instance_id,
      harness: harness.identifier(),
      model: model,
      result: result,
      grade: grade,
      started_at: started_at,
      finished_at: DateTime.utc_now(),
      error: error
    }

    {:ok, _path} = Storage.save(record, results_root)
    _ = safe_callback(on_record, record)
    record
  end

  defp normalize_overrides(map) when is_map(map), do: map
  defp normalize_overrides(list) when is_list(list), do: Map.new(list)

  defp safe_callback(fun, record) when is_function(fun, 1) do
    try do
      fun.(record)
    rescue
      e ->
        Logger.warning("on_record callback raised: #{inspect(e)}")
        :error
    end
  end
end
