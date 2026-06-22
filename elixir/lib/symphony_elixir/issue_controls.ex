defmodule SymphonyElixir.IssueControls do
  @moduledoc """
  Parses optional agent control sections from issue-form Markdown.
  """

  @allowed_usage_presets ~w(light standard deep max)
  @allowed_goal_modes ~w(task goal)
  @allowed_checkpoint_policies ~w(validated-slice final-handoff comments-only)

  @default_controls %{
    "codex_usage_preset" => "standard",
    "codex_token_budget" => nil,
    "codex_time_budget_minutes" => nil,
    "codex_max_turns" => nil,
    "goal_mode" => "task",
    "goal_prompt" => nil,
    "agent_prompt" => nil,
    "checkpoint_policy" => "validated-slice",
    "checkpoint_note" => nil,
    "valid" => true,
    "errors" => []
  }

  @section_keys %{
    "codex usage preset" => "codex_usage_preset",
    "codex token budget" => "codex_token_budget",
    "codex time budget minutes" => "codex_time_budget_minutes",
    "codex max turns" => "codex_max_turns",
    "goal mode" => "goal_mode",
    "goal prompt" => "goal_prompt",
    "exact agent prompt" => "agent_prompt",
    "checkpoint policy" => "checkpoint_policy",
    "checkpoint note" => "checkpoint_note"
  }

  @spec from_body(String.t() | nil) :: map()
  def from_body(body) when is_binary(body) do
    body
    |> extract_sections()
    |> controls_from_sections()
    |> validate_controls()
  end

  def from_body(_body), do: @default_controls

  @spec error_summary(map()) :: String.t()
  def error_summary(%{"errors" => errors}) when is_list(errors) do
    Enum.join(errors, "; ")
  end

  def error_summary(_controls), do: ""

  @spec valid?(map()) :: boolean()
  def valid?(%{"valid" => true}), do: true
  def valid?(_controls), do: false

  defp extract_sections(body) do
    body
    |> String.split("\n")
    |> Enum.reduce({nil, [], %{}}, &collect_section/2)
    |> flush_section()
  end

  defp collect_section(line, {current_heading, current_lines, sections}) do
    case Regex.run(~r/^\#{2,6}\s+(.+?)\s*$/, line) do
      [_, heading] ->
        sections = put_section(sections, current_heading, current_lines)
        {normalize_heading(heading), [], sections}

      nil ->
        {current_heading, [line | current_lines], sections}
    end
  end

  defp flush_section({current_heading, current_lines, sections}) do
    put_section(sections, current_heading, current_lines)
  end

  defp put_section(sections, nil, _lines), do: sections

  defp put_section(sections, heading, lines) do
    value =
      lines
      |> Enum.reverse()
      |> Enum.join("\n")
      |> clean_section_value()

    Map.put(sections, heading, value)
  end

  defp clean_section_value(value) do
    value
    |> String.replace("<!--", "")
    |> String.replace("-->", "")
    |> String.trim()
    |> blank_to_nil()
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil("_No response_"), do: nil
  defp blank_to_nil(value), do: value

  defp controls_from_sections(sections) do
    Enum.reduce(@section_keys, @default_controls, fn {heading, key}, controls ->
      case Map.get(sections, heading) do
        nil -> controls
        value -> Map.put(controls, key, normalize_control_value(key, value))
      end
    end)
  end

  defp normalize_control_value("codex_usage_preset", value), do: first_word_slug(value)
  defp normalize_control_value("goal_mode", value), do: first_word_slug(value)
  defp normalize_control_value("checkpoint_policy", value), do: normalize_checkpoint_policy(value)

  defp normalize_control_value(key, value) when key in ["codex_token_budget", "codex_time_budget_minutes", "codex_max_turns"] do
    parse_optional_positive_integer(value)
  end

  defp normalize_control_value(_key, value), do: value

  defp first_word_slug(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.split(~r/\s+|-/, parts: 2)
    |> List.first()
    |> normalize_heading()
  end

  defp normalize_checkpoint_policy(value) do
    normalized = normalize_heading(value)

    cond do
      String.contains?(normalized, "validated slice") -> "validated-slice"
      String.contains?(normalized, "final handoff") -> "final-handoff"
      String.contains?(normalized, "comments only") -> "comments-only"
      true -> normalized
    end
  end

  defp parse_optional_positive_integer(nil), do: nil

  defp parse_optional_positive_integer(value) do
    trimmed = String.trim(to_string(value))

    case Integer.parse(trimmed) do
      {integer, ""} when integer > 0 -> integer
      _ -> {:invalid_integer, value}
    end
  end

  defp validate_controls(controls) do
    errors =
      []
      |> validate_in("Codex usage preset", controls["codex_usage_preset"], @allowed_usage_presets)
      |> validate_integer("Codex token budget", controls["codex_token_budget"])
      |> validate_integer("Codex time budget minutes", controls["codex_time_budget_minutes"])
      |> validate_integer("Codex max turns", controls["codex_max_turns"])
      |> validate_in("Goal mode", controls["goal_mode"], @allowed_goal_modes)
      |> validate_goal_prompt(controls)
      |> validate_in("Checkpoint policy", controls["checkpoint_policy"], @allowed_checkpoint_policies)

    %{controls | "valid" => errors == [], "errors" => Enum.reverse(errors)}
  end

  defp validate_in(errors, label, value, allowed_values) do
    if value in allowed_values do
      errors
    else
      ["#{label} must be one of #{Enum.join(allowed_values, ", ")}" | errors]
    end
  end

  defp validate_integer(errors, _label, nil), do: errors
  defp validate_integer(errors, _label, value) when is_integer(value), do: errors

  defp validate_integer(errors, label, {:invalid_integer, value}) do
    ["#{label} must be a positive integer; got #{inspect(value)}" | errors]
  end

  defp validate_integer(errors, label, value) do
    ["#{label} must be a positive integer; got #{inspect(value)}" | errors]
  end

  defp validate_goal_prompt(errors, %{"goal_mode" => "goal", "goal_prompt" => prompt})
       when is_binary(prompt) do
    if String.trim(prompt) == "" do
      ["Goal prompt is required when Goal mode is Goal" | errors]
    else
      errors
    end
  end

  defp validate_goal_prompt(errors, %{"goal_mode" => "goal"}) do
    ["Goal prompt is required when Goal mode is Goal" | errors]
  end

  defp validate_goal_prompt(errors, _controls), do: errors

  defp normalize_heading(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, " ")
    |> String.trim()
  end
end
