defmodule SwebenchElixir.Grade do
  @moduledoc """
  Result of grading a candidate patch against an `Instance`. The primary
  field is `resolved`; `checks` carries the underlying gates that produced
  the primary verdict.
  """

  defstruct resolved: false,
            checks: %{
              patch_applies: false,
              compile: false,
              fail_to_pass: false,
              pass_to_pass: false
            },
            logs: %{},
            error: nil

  @type checks :: %{
          patch_applies: boolean(),
          compile: boolean(),
          fail_to_pass: boolean(),
          pass_to_pass: boolean()
        }

  @type t :: %__MODULE__{
          resolved: boolean(),
          checks: checks(),
          logs: map(),
          error: term() | nil
        }
end
