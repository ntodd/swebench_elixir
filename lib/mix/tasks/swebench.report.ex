defmodule Mix.Tasks.Swebench.Report do
  @shortdoc "Aggregate run records into a table, CSV, or JSON"

  @moduledoc """
  Read every `record.json` under a results directory and emit a comparable
  view. By default reads from `./results/` and prints a text table; filters
  let you scope to particular instances, models, or harnesses.

  ## Usage

      mix swebench.report [--results-root DIR]
                          [--instance ID ...]
                          [--model PROVIDER/MODEL_ID ...]
                          [--harness NAME ...]
                          [--format text|csv|json]

  ## Examples

      # Everything in the default results dir, as a text table
      mix swebench.report

      # Just claude-sonnet-4-6 results
      mix swebench.report --model claude-sonnet-4-6

      # Compare two models across two instances, output CSV for spreadsheet
      mix swebench.report \\
          --instance plug-003 --instance plug-004 \\
          --model anthropic/claude-sonnet-4-6 \\
          --model anthropic/claude-haiku-4-5 \\
          --format csv > out.csv

  ## Output formats

  - `text` (default): left-aligned table with one row per run plus a
    single-line headline summary (resolved_rate, total cost, total tokens,
    total iterations, total wall-clock).
  - `csv`: header row + one row per run, comma-separated.
  - `json`: a single JSON object with `records` (the raw record list,
    post-filter) and `summary` (the aggregate map). Useful for piping
    into jq.
  """

  use Mix.Task

  alias SwebenchElixir.Report

  @impl Mix.Task
  def run(argv) do
    {results_root, opts, format} = parse_args(argv)

    Mix.Task.run("app.start")

    records =
      results_root
      |> Report.load_records()
      |> Report.filter(opts)

    output =
      case format do
        :text -> Report.to_text(records)
        :csv -> Report.to_csv(records)
        :json -> render_json(records)
      end

    IO.write(output)
  end

  @doc false
  @spec parse_args([String.t()]) :: {Path.t(), keyword(), :text | :csv | :json}
  def parse_args(argv) do
    {flags, _positional, _} =
      OptionParser.parse(argv,
        strict: [
          results_root: :string,
          instance: :keep,
          model: :keep,
          harness: :keep,
          format: :string
        ]
      )

    results_root = Keyword.get(flags, :results_root, Path.expand("results"))
    format = parse_format(Keyword.get(flags, :format, "text"))

    filter_opts = [
      instance: Keyword.get_values(flags, :instance),
      model: Keyword.get_values(flags, :model),
      harness: Keyword.get_values(flags, :harness)
    ]

    {results_root, filter_opts, format}
  end

  defp parse_format("text"), do: :text
  defp parse_format("csv"), do: :csv
  defp parse_format("json"), do: :json

  defp parse_format(other) do
    Mix.raise("unknown --format #{inspect(other)}; expected text | csv | json")
  end

  defp render_json(records) do
    %{records: records, summary: Report.summarize(records)}
    |> Jason.encode!(pretty: true)
    |> Kernel.<>("\n")
  end
end
