defmodule SymphonyElixir.Codex.UsageProfile do
  @moduledoc """
  Resolves issue-requested Codex usage controls against workflow-owned profiles.
  """

  alias SymphonyElixir.Config.Schema
  alias SymphonyElixir.Linear.Issue

  @default_profiles %{
    "light" => %{"max_turns" => 1, "turn_timeout_ms" => 1_800_000},
    "standard" => %{"max_turns" => 3, "turn_timeout_ms" => 3_600_000},
    "deep" => %{"max_turns" => 6, "turn_timeout_ms" => 7_200_000},
    "max" => %{"max_turns" => 10, "turn_timeout_ms" => 14_400_000}
  }

  @type resolved :: %{
          name: String.t(),
          command: String.t(),
          max_turns: pos_integer(),
          turn_timeout_ms: pos_integer(),
          token_budget: pos_integer() | nil,
          time_budget_minutes: pos_integer() | nil
        }

  @spec resolve(Issue.t(), Schema.t()) :: resolved()
  def resolve(%Issue{} = issue, %Schema{} = settings) do
    controls = issue.controls || %{}
    controls_present? = Map.has_key?(controls, "codex_usage_preset")
    preset = Map.get(controls, "codex_usage_preset", "standard")
    profile = profile(settings, preset, controls_present?)

    %{
      name: preset,
      command: string_value(profile["command"]) || settings.codex.command,
      max_turns: positive_integer(controls["codex_max_turns"]) || positive_integer(profile["max_turns"]) || settings.agent.max_turns,
      turn_timeout_ms: turn_timeout_ms(controls, profile, settings),
      token_budget: positive_integer(controls["codex_token_budget"]) || positive_integer(profile["token_budget"]),
      time_budget_minutes: positive_integer(controls["codex_time_budget_minutes"])
    }
  end

  defp profile(settings, preset, true) do
    default = Map.get(@default_profiles, preset, @default_profiles["standard"])
    configured = get_in(settings.codex.usage_profiles, [preset]) || %{}
    Map.merge(default, configured)
  end

  defp profile(settings, preset, false) do
    get_in(settings.codex.usage_profiles, [preset]) || %{}
  end

  defp turn_timeout_ms(controls, profile, settings) do
    case positive_integer(controls["codex_time_budget_minutes"]) do
      minutes when is_integer(minutes) -> minutes * 60_000
      nil -> positive_integer(profile["turn_timeout_ms"]) || settings.codex.turn_timeout_ms
    end
  end

  defp positive_integer(value) when is_integer(value) and value > 0, do: value
  defp positive_integer(_value), do: nil

  defp string_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp string_value(_value), do: nil
end
