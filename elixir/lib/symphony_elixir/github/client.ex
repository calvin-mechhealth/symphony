defmodule SymphonyElixir.GitHub.Client do
  @moduledoc """
  Thin GitHub REST client for polling GitHub Issues.
  """

  require Logger

  alias SymphonyElixir.{Config, IssueControls, Linear.Issue}

  @api_version "2022-11-28"
  @default_endpoint "https://api.github.com"
  @issue_page_size 100
  @max_error_body_log_bytes 1_000

  @spec fetch_candidate_issues() :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues do
    with {:ok, repo} <- configured_repository(),
         {:ok, assignee_filter} <- routing_assignee_filter() do
      fetch_issues_by_states(repo, Config.settings!().tracker.active_states, assignee_filter)
    end
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states(state_names) when is_list(state_names) do
    with {:ok, repo} <- configured_repository() do
      fetch_issues_by_states(repo, state_names, nil)
    end
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) when is_list(issue_ids) do
    with {:ok, default_repo} <- configured_repository() do
      fetch_issue_states(issue_ids, default_repo)
    end
  end

  @spec create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def create_comment(issue_id, body) when is_binary(issue_id) and is_binary(body) do
    with {:ok, default_repo} <- configured_repository(),
         {:ok, repo, number} <- parse_issue_ref(issue_id, default_repo),
         {:ok, %{status: status}} when status in [200, 201] <-
           request(:post, issue_comments_path(repo, number), json: %{"body" => body}) do
      :ok
    else
      {:ok, response} -> {:error, {:github_api_status, response.status}}
      {:error, reason} -> {:error, reason}
      :error -> {:error, :invalid_github_issue_ref}
    end
  end

  @spec update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_state(issue_id, state_name) when is_binary(issue_id) and is_binary(state_name) do
    with {:ok, github_state} <- github_issue_state(state_name),
         {:ok, default_repo} <- configured_repository(),
         {:ok, repo, number} <- parse_issue_ref(issue_id, default_repo),
         {:ok, %{status: status}} when status in [200, 201] <-
           request(:patch, issue_path(repo, number), json: %{"state" => github_state}) do
      :ok
    else
      {:ok, response} -> {:error, {:github_api_status, response.status}}
      {:error, reason} -> {:error, reason}
      :error -> {:error, :invalid_github_issue_ref}
    end
  end

  @spec mark_blocked(String.t(), String.t()) :: :ok | {:error, term()}
  def mark_blocked(issue_id, reason) when is_binary(issue_id) and is_binary(reason) do
    blocked_label = "codex:symphony-blocked"
    ready_labels = Config.settings!().tracker.required_labels

    with :ok <- create_comment(issue_id, blocked_comment(reason)),
         :ok <- add_issue_labels(issue_id, [blocked_label]),
         :ok <- remove_issue_labels(issue_id, ready_labels) do
      :ok
    end
  end

  @doc false
  @spec normalize_issue_for_test(map(), {String.t(), String.t()}) :: Issue.t() | nil
  def normalize_issue_for_test(issue, repo), do: normalize_issue(issue, repo, nil)

  @doc false
  @spec parse_issue_ref_for_test(String.t(), {String.t(), String.t()}) ::
          {:ok, {String.t(), String.t()}, pos_integer()} | :error
  def parse_issue_ref_for_test(issue_id, default_repo), do: parse_issue_ref(issue_id, default_repo)

  defp fetch_issues_by_states(_repo, [], _assignee_filter), do: {:ok, []}

  defp fetch_issues_by_states(repo, state_names, assignee_filter) do
    normalized_states =
      state_names
      |> Enum.map(&normalize_state/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    github_state = github_list_state(normalized_states)

    repo
    |> fetch_issue_pages(%{state: github_state}, 1, [])
    |> case do
      {:ok, issues} ->
        normalized =
          issues
          |> Enum.map(&normalize_issue(&1, repo, assignee_filter))
          |> Enum.reject(&is_nil/1)
          |> Enum.filter(&issue_state_in?(&1, normalized_states))

        {:ok, normalized}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_issue_pages(repo, params, page, acc_issues) do
    params =
      params
      |> Map.put(:per_page, @issue_page_size)
      |> Map.put(:page, page)
      |> maybe_put_required_labels()

    case request(:get, issues_path(repo), params: params) do
      {:ok, %{status: 200, body: body}} when is_list(body) ->
        updated_acc = Enum.reverse(body, acc_issues)

        if length(body) == @issue_page_size do
          fetch_issue_pages(repo, params, page + 1, updated_acc)
        else
          {:ok, Enum.reverse(updated_acc)}
        end

      {:ok, response} ->
        log_api_status("GitHub issues fetch failed", response)
        {:error, {:github_api_status, response.status}}

      {:error, reason} ->
        Logger.error("GitHub issues fetch failed: #{inspect(reason)}")
        {:error, {:github_api_request, reason}}
    end
  end

  defp fetch_issue_by_id(default_repo, issue_id) do
    case parse_issue_ref(issue_id, default_repo) do
      {:ok, repo, number} ->
        case request(:get, issue_path(repo, number), params: %{}) do
          {:ok, %{status: 200, body: body}} ->
            {:ok, normalize_issue(body, repo, nil)}

          {:ok, %{status: 404}} ->
            {:ok, nil}

          {:ok, response} ->
            log_api_status("GitHub issue fetch failed", response)
            {:error, {:github_api_status, response.status}}

          {:error, reason} ->
            Logger.error("GitHub issue fetch failed: #{inspect(reason)}")
            {:error, {:github_api_request, reason}}
        end

      :error ->
        {:error, :invalid_github_issue_ref}
    end
  end

  defp fetch_issue_states(issue_ids, default_repo) do
    issue_ids
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, []}, fn issue_id, {:ok, issues} ->
      default_repo
      |> fetch_issue_by_id(issue_id)
      |> accumulate_issue_state(issues)
    end)
    |> finalize_issue_states()
  end

  defp accumulate_issue_state({:ok, nil}, issues), do: {:cont, {:ok, issues}}
  defp accumulate_issue_state({:ok, %Issue{} = issue}, issues), do: {:cont, {:ok, [issue | issues]}}
  defp accumulate_issue_state({:error, reason}, _issues), do: {:halt, {:error, reason}}

  defp finalize_issue_states({:ok, issues}), do: {:ok, Enum.reverse(issues)}
  defp finalize_issue_states({:error, reason}), do: {:error, reason}

  defp configured_repository do
    tracker = Config.settings!().tracker

    if is_nil(tracker.api_key) do
      {:error, :missing_github_api_token}
    else
      parse_repository(tracker.repository)
    end
  end

  defp parse_repository(repository) when is_binary(repository) do
    case repository |> String.trim() |> String.split("/", parts: 2) do
      [owner, repo] when owner != "" and repo != "" -> {:ok, {owner, repo}}
      _ -> {:error, :missing_github_repository}
    end
  end

  defp parse_repository(_repository), do: {:error, :missing_github_repository}

  defp normalize_issue(%{"pull_request" => _}, _repo, _assignee_filter), do: nil

  defp normalize_issue(issue, {owner, repo}, assignee_filter) when is_map(issue) do
    number = issue["number"]

    if is_integer(number) do
      %Issue{
        id: "#{owner}/#{repo}##{number}",
        identifier: "#{owner}/#{repo}##{number}",
        title: issue["title"],
        description: issue["body"],
        priority: nil,
        state: issue["state"],
        branch_name: nil,
        url: issue["html_url"],
        assignee_id: primary_assignee_login(issue),
        controls: IssueControls.from_body(issue["body"]),
        blocked_by: [],
        labels: extract_labels(issue),
        assigned_to_worker: assigned_to_worker?(issue, assignee_filter),
        created_at: parse_datetime(issue["created_at"]),
        updated_at: parse_datetime(issue["updated_at"])
      }
    end
  end

  defp normalize_issue(_issue, _repo, _assignee_filter), do: nil

  defp add_issue_labels(issue_id, labels) when is_list(labels) do
    labels = labels |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    if labels == [] do
      :ok
    else
      with {:ok, default_repo} <- configured_repository(),
           {:ok, repo, number} <- parse_issue_ref(issue_id, default_repo),
           {:ok, %{status: status}} when status in [200, 201] <-
             request(:post, issue_labels_path(repo, number), json: %{"labels" => labels}) do
        :ok
      else
        {:ok, response} -> {:error, {:github_api_status, response.status}}
        {:error, reason} -> {:error, reason}
        :error -> {:error, :invalid_github_issue_ref}
      end
    end
  end

  defp remove_issue_labels(issue_id, labels) when is_list(labels) do
    labels
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.reduce_while(:ok, fn label, :ok ->
      case remove_issue_label(issue_id, label) do
        :ok -> {:cont, :ok}
        {:error, {:github_api_status, 404}} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp remove_issue_label(issue_id, label) do
    with {:ok, default_repo} <- configured_repository(),
         {:ok, repo, number} <- parse_issue_ref(issue_id, default_repo),
         {:ok, %{status: status}} when status in [200, 204] <-
           request(:delete, issue_label_path(repo, number, label), params: %{}) do
      :ok
    else
      {:ok, response} -> {:error, {:github_api_status, response.status}}
      {:error, reason} -> {:error, reason}
      :error -> {:error, :invalid_github_issue_ref}
    end
  end

  defp blocked_comment(reason) do
    [
      "Symphony blocked this issue before dispatch.",
      "",
      "Reason:",
      reason
    ]
    |> Enum.join("\n")
  end

  defp issue_state_in?(%Issue{state: state}, []), do: normalize_state(state) in ["open", "closed"]

  defp issue_state_in?(%Issue{state: state}, normalized_states) do
    normalize_state(state) in normalized_states
  end

  defp extract_labels(%{"labels" => labels}) when is_list(labels) do
    labels
    |> Enum.map(fn
      %{"name" => name} when is_binary(name) -> name
      name when is_binary(name) -> name
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&normalize_label/1)
  end

  defp extract_labels(_issue), do: []

  defp primary_assignee_login(issue) do
    issue
    |> assignee_logins()
    |> List.first()
  end

  defp assigned_to_worker?(_issue, nil), do: true

  defp assigned_to_worker?(issue, %{login: login}) when is_binary(login) do
    issue
    |> assignee_logins()
    |> Enum.any?(&(&1 == String.downcase(login)))
  end

  defp assigned_to_worker?(_issue, _assignee_filter), do: false

  defp assignee_logins(%{"assignees" => assignees}) when is_list(assignees) do
    assignees
    |> Enum.map(&assignee_login/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp assignee_logins(%{"assignee" => assignee}), do: assignee_login(assignee) |> List.wrap()
  defp assignee_logins(_issue), do: []

  defp assignee_login(%{"login" => login}) when is_binary(login), do: String.downcase(String.trim(login))
  defp assignee_login(_assignee), do: nil

  defp routing_assignee_filter do
    case Config.settings!().tracker.assignee do
      nil ->
        {:ok, nil}

      assignee ->
        case normalize_assignee(assignee) do
          nil -> {:ok, nil}
          "me" -> viewer_assignee_filter()
          login -> {:ok, %{login: login}}
        end
    end
  end

  defp viewer_assignee_filter do
    case request(:get, "/user", params: %{}) do
      {:ok, %{status: 200, body: %{"login" => login}}} when is_binary(login) ->
        {:ok, %{login: String.downcase(login)}}

      {:ok, response} ->
        log_api_status("GitHub viewer lookup failed", response)
        {:error, {:github_api_status, response.status}}

      {:error, reason} ->
        {:error, {:github_api_request, reason}}
    end
  end

  defp parse_issue_ref(issue_id, default_repo) when is_binary(issue_id) do
    trimmed = String.trim(issue_id)

    cond do
      Regex.match?(~r/^[^\/#\s]+\/[^\/#\s]+#\d+$/, trimmed) ->
        [repo_part, number_part] = String.split(trimmed, "#", parts: 2)
        [owner, repo] = String.split(repo_part, "/", parts: 2)
        parse_issue_number(number_part, {owner, repo})

      Regex.match?(~r/^#?\d+$/, trimmed) ->
        parse_issue_number(String.trim_leading(trimmed, "#"), default_repo)

      true ->
        :error
    end
  end

  defp parse_issue_ref(_issue_id, _default_repo), do: :error

  defp parse_issue_number(number_part, repo) do
    case Integer.parse(number_part) do
      {number, ""} when number > 0 -> {:ok, repo, number}
      _ -> :error
    end
  end

  defp github_issue_state(state_name) do
    case normalize_state(state_name) do
      state when state in ["open", "todo", "in progress", "rework"] -> {:ok, "open"}
      state when state in ["closed", "done", "cancelled", "canceled", "duplicate"] -> {:ok, "closed"}
      _ -> {:error, :unsupported_github_issue_state}
    end
  end

  defp github_list_state(states) do
    cond do
      "open" in states and "closed" in states -> "all"
      "closed" in states -> "closed"
      true -> "open"
    end
  end

  defp maybe_put_required_labels(params) do
    required_labels = Config.settings!().tracker.required_labels

    if required_labels == [] do
      params
    else
      Map.put(params, :labels, Enum.join(required_labels, ","))
    end
  end

  defp request(method, path, opts) when is_atom(method) and is_binary(path) and is_list(opts) do
    request_fun = Application.get_env(:symphony_elixir, :github_request_fun, &http_request/3)
    request_fun.(method, path, opts)
  end

  defp http_request(method, path, opts) do
    with {:ok, headers} <- github_headers() do
      Req.request(
        Keyword.merge(opts,
          method: method,
          url: endpoint_url(path),
          headers: headers,
          connect_options: [timeout: 30_000],
          receive_timeout: 30_000
        )
      )
    end
  end

  defp github_headers do
    case Config.settings!().tracker.api_key do
      nil ->
        {:error, :missing_github_api_token}

      token ->
        {:ok,
         [
           {"Accept", "application/vnd.github+json"},
           {"Authorization", "Bearer #{token}"},
           {"X-GitHub-Api-Version", @api_version},
           {"User-Agent", "symphony-elixir-github"}
         ]}
    end
  end

  defp endpoint_url(path) do
    endpoint =
      Config.settings!().tracker.endpoint
      |> default_endpoint()
      |> String.trim_trailing("/")

    endpoint <> path
  end

  defp default_endpoint(nil), do: @default_endpoint
  defp default_endpoint(""), do: @default_endpoint
  defp default_endpoint(endpoint) when is_binary(endpoint), do: endpoint

  defp issues_path(repo), do: "/repos/#{repo_path(repo)}/issues"
  defp issue_path(repo, number), do: "/repos/#{repo_path(repo)}/issues/#{number}"
  defp issue_comments_path(repo, number), do: issue_path(repo, number) <> "/comments"
  defp issue_labels_path(repo, number), do: issue_path(repo, number) <> "/labels"
  defp issue_label_path(repo, number, label), do: issue_labels_path(repo, number) <> "/" <> URI.encode(label)

  defp repo_path({owner, repo}), do: URI.encode(owner) <> "/" <> URI.encode(repo)

  defp parse_datetime(nil), do: nil

  defp parse_datetime(raw) when is_binary(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp parse_datetime(_raw), do: nil

  defp normalize_label(label) when is_binary(label) do
    label
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_state(state_name) when is_binary(state_name) do
    state_name
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_state(_state_name), do: ""

  defp normalize_assignee(assignee) when is_binary(assignee) do
    case assignee |> String.trim() |> String.downcase() do
      "" -> nil
      login -> login
    end
  end

  defp normalize_assignee(_assignee), do: nil

  defp log_api_status(message, response) do
    Logger.error("#{message} status=#{response.status} body=#{summarize_error_body(Map.get(response, :body))}")
  end

  defp summarize_error_body(body) when is_binary(body) do
    body
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> truncate_error_body()
    |> inspect()
  end

  defp summarize_error_body(body) do
    body
    |> inspect(limit: 20, printable_limit: @max_error_body_log_bytes)
    |> truncate_error_body()
  end

  defp truncate_error_body(body) when is_binary(body) do
    if byte_size(body) > @max_error_body_log_bytes do
      binary_part(body, 0, @max_error_body_log_bytes) <> "...<truncated>"
    else
      body
    end
  end
end
