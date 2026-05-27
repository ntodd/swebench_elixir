defmodule SwebenchElixir.Report do
  @moduledoc """
  Aggregate `RunRecord`s from a results directory and render them as a
  text table, CSV, or summary line. Pure functions only — the Mix task
  `swebench.report` is a thin shell over this module.

  Records are loaded as plain maps (the same JSON shape `Storage.save/2`
  writes); no struct rehydration is needed for read-only reporting.
  """

  @type record :: map()

  @type filter_opts :: [
          instance: [String.t()],
          model: [String.t()],
          harness: [String.t()],
          sweep: String.t() | nil
        ]

  @type summary :: %{
          total_runs: non_neg_integer(),
          resolved: non_neg_integer(),
          errored: non_neg_integer(),
          resolved_rate: float(),
          total_cost_usd: float(),
          total_tokens_input: non_neg_integer(),
          total_tokens_output: non_neg_integer(),
          total_iterations: non_neg_integer(),
          total_wall_clock_seconds: float()
        }

  @doc """
  Load every `record.json` under `results_root`. Each subdirectory under
  the root corresponds to one `run_id`. Sweep manifest files
  (`sweep-*.json`) and other top-level files are ignored.
  """
  @spec load_records(Path.t()) :: [record()]
  def load_records(results_root) do
    case File.ls(results_root) do
      {:ok, entries} ->
        entries
        |> Enum.map(fn entry -> Path.join([results_root, entry, "record.json"]) end)
        |> Enum.filter(&File.regular?/1)
        |> Enum.map(&load_one/1)
        |> Enum.reject(&is_nil/1)

      {:error, _} ->
        []
    end
  end

  defp load_one(path) do
    with {:ok, bin} <- File.read(path),
         {:ok, map} <- Jason.decode(bin) do
      map
    else
      _ -> nil
    end
  end

  @doc """
  Filter records by any combination of `:instance`, `:model`, `:harness`.

  Each option takes a list of acceptable values; a record matches a key
  if its value is in the list (or if the option is absent). The `:model`
  filter accepts either bare `model_id` (`"claude-sonnet-4-6"`) or the
  fully-qualified `"provider/model-id"` form.
  """
  @spec filter([record()], filter_opts()) :: [record()]
  def filter(records, opts) do
    instance_ids = Keyword.get(opts, :instance, [])
    model_strs = Keyword.get(opts, :model, [])
    harness_strs = Keyword.get(opts, :harness, [])

    Enum.filter(records, fn r ->
      instance_match?(r, instance_ids) and
        model_match?(r, model_strs) and
        harness_match?(r, harness_strs)
    end)
  end

  defp instance_match?(_r, []), do: true
  defp instance_match?(r, ids), do: r["instance_id"] in ids

  defp model_match?(_r, []), do: true

  defp model_match?(r, model_strs) do
    model = r["model"] || %{}
    bare = model["model_id"]
    qualified = "#{model["provider"]}/#{model["model_id"]}"

    Enum.any?(model_strs, fn s -> s == bare or s == qualified end)
  end

  defp harness_match?(_r, []), do: true
  defp harness_match?(r, names), do: r["harness"] in names

  @doc "Compute headline aggregates across a list of records."
  @spec summarize([record()]) :: summary()
  def summarize(records) do
    total = length(records)

    resolved =
      Enum.count(records, fn r ->
        grade = r["grade"]
        is_map(grade) and grade["resolved"] == true
      end)

    errored = Enum.count(records, fn r -> r["error"] not in [nil, ""] end)

    {cost, tokens_in, tokens_out, iters, wall} =
      Enum.reduce(records, {0.0, 0, 0, 0, 0.0}, fn r, {c, i, o, it, w} ->
        result = r["result"] || %{}

        {
          c + numeric(result["api_cost_usd"]),
          i + integer(result["tokens_input"]),
          o + integer(result["tokens_output"]),
          it + integer(result["iterations"]),
          w + numeric(result["wall_clock_seconds"])
        }
      end)

    %{
      total_runs: total,
      resolved: resolved,
      errored: errored,
      resolved_rate: if(total > 0, do: resolved / total, else: 0.0),
      total_cost_usd: cost,
      total_tokens_input: tokens_in,
      total_tokens_output: tokens_out,
      total_iterations: iters,
      total_wall_clock_seconds: wall
    }
  end

  defp integer(n) when is_integer(n), do: n
  defp integer(_), do: 0

  defp numeric(n) when is_number(n), do: n * 1.0
  defp numeric(_), do: 0.0

  @doc """
  Render records as a left-aligned text table followed by a one-line
  summary. Suitable for printing to a terminal.
  """
  @spec to_text([record()], keyword()) :: String.t()
  def to_text(records, _opts \\ []) do
    rows = Enum.map(records, &row_for/1)

    headers = ["instance", "model", "iter", "tok_in", "tok_out", "cost_usd", "wall_s", "status"]
    table = format_table([headers | rows])

    summary = summarize(records)

    summary_line =
      "Total: #{summary.resolved}/#{summary.total_runs} resolved" <>
        " (resolved_rate=#{Float.round(summary.resolved_rate, 3)})" <>
        ", $#{Float.round(summary.total_cost_usd, 4)}" <>
        ", #{summary.total_tokens_input} in / #{summary.total_tokens_output} out tokens" <>
        ", #{summary.total_iterations} iter" <>
        ", #{Float.round(summary.total_wall_clock_seconds, 1)}s wall"

    table <> "\n" <> summary_line <> "\n"
  end

  defp row_for(record) do
    result = record["result"] || %{}
    grade = record["grade"] || %{}

    status =
      cond do
        record["error"] not in [nil, ""] -> "ERROR"
        grade["resolved"] == true -> "RESOLVED"
        true -> "FAILED"
      end

    model_id = (record["model"] || %{})["model_id"] || ""

    [
      record["instance_id"] || "",
      model_id,
      to_string(result["iterations"] || 0),
      to_string(result["tokens_input"] || 0),
      to_string(result["tokens_output"] || 0),
      :erlang.float_to_binary(numeric(result["api_cost_usd"]), decimals: 4),
      :erlang.float_to_binary(numeric(result["wall_clock_seconds"]), decimals: 1),
      status
    ]
  end

  defp format_table(rows) do
    widths =
      rows
      |> Enum.zip()
      |> Enum.map(fn col_tuple ->
        col_tuple |> Tuple.to_list() |> Enum.map(&String.length/1) |> Enum.max()
      end)

    rows
    |> Enum.map_join("\n", fn row ->
      row
      |> Enum.zip(widths)
      |> Enum.map_join("  ", fn {cell, w} -> String.pad_trailing(cell, w) end)
      |> String.trim_trailing()
    end)
  end

  @doc """
  Render records as CSV. Header row included.
  """
  @spec to_csv([record()]) :: String.t()
  def to_csv(records) do
    header = [
      "run_id",
      "instance_id",
      "harness",
      "provider",
      "model_id",
      "iterations",
      "tokens_input",
      "tokens_output",
      "cache_read_tokens",
      "cache_write_tokens",
      "api_cost_usd",
      "wall_clock_seconds",
      "stop_reason",
      "resolved",
      "error"
    ]

    rows = Enum.map(records, &csv_row/1)
    Enum.map_join([header | rows], "\n", &csv_line/1) <> "\n"
  end

  defp csv_row(record) do
    result = record["result"] || %{}
    model = record["model"] || %{}
    grade = record["grade"] || %{}

    [
      record["run_id"],
      record["instance_id"],
      record["harness"],
      model["provider"],
      model["model_id"],
      result["iterations"],
      result["tokens_input"],
      result["tokens_output"],
      result["cache_read_tokens"],
      result["cache_write_tokens"],
      result["api_cost_usd"],
      result["wall_clock_seconds"],
      result["stop_reason"],
      grade["resolved"],
      record["error"]
    ]
    |> Enum.map(&csv_cell/1)
  end

  defp csv_line(cells), do: Enum.join(cells, ",")

  defp csv_cell(nil), do: ""
  defp csv_cell(true), do: "true"
  defp csv_cell(false), do: "false"
  defp csv_cell(n) when is_number(n), do: to_string(n)

  defp csv_cell(s) when is_binary(s) do
    if String.contains?(s, [",", "\"", "\n"]) do
      ~s("#{String.replace(s, ~s("), ~s(""))}")
    else
      s
    end
  end

  defp csv_cell(other), do: csv_cell(to_string(other))
end
