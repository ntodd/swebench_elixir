defmodule SwebenchElixir.ModelConfigTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.ModelConfig

  test "new/1 builds a model config with required + default fields" do
    cfg =
      ModelConfig.new(%{
        provider: "anthropic",
        model_id: "claude-opus-4-7-20260416"
      })

    assert cfg.provider == "anthropic"
    assert cfg.model_id == "claude-opus-4-7-20260416"
    assert cfg.temperature == 0.0
    assert is_nil(cfg.max_output_tokens) or is_integer(cfg.max_output_tokens)
  end

  test "new/1 honors overrides" do
    cfg =
      ModelConfig.new(%{
        provider: "openai",
        model_id: "gpt-5.5",
        temperature: 0.2,
        max_output_tokens: 16_000,
        display_name: "GPT-5.5",
        reasoning_effort: "high"
      })

    assert cfg.temperature == 0.2
    assert cfg.max_output_tokens == 16_000
    assert cfg.reasoning_effort == "high"
  end

  test "new/1 raises without provider or model_id" do
    assert_raise ArgumentError, fn -> ModelConfig.new(%{provider: "anthropic"}) end
    assert_raise ArgumentError, fn -> ModelConfig.new(%{model_id: "x"}) end
  end
end
