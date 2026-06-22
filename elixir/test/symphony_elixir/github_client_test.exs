defmodule SymphonyElixir.GitHubClientTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.GitHub.Client, as: GitHubClient

  test "normalizes GitHub issues into Symphony issues" do
    issue =
      GitHubClient.normalize_issue_for_test(
        %{
          "number" => 42,
          "title" => "Wire GitHub issue dispatch",
          "body" => """
          Acceptance criteria here.

          ### Codex usage preset

          Light - gpt-5.5 low, narrow docs/copy/check task
          """,
          "state" => "open",
          "html_url" => "https://github.com/mechanistic-health/platform/issues/42",
          "labels" => [%{"name" => "Codex:Ready"}, %{"name" => "Agent-Task"}],
          "assignees" => [%{"login" => "Calvin-MechHealth"}],
          "created_at" => "2026-06-22T01:02:03Z",
          "updated_at" => "2026-06-22T04:05:06Z"
        },
        {"mechanistic-health", "platform"}
      )

    assert issue.id == "mechanistic-health/platform#42"
    assert issue.identifier == "mechanistic-health/platform#42"
    assert issue.title == "Wire GitHub issue dispatch"
    assert issue.description =~ "Acceptance criteria here."
    assert issue.controls["codex_usage_preset"] == "light"
    assert issue.controls["goal_mode"] == "task"
    assert issue.state == "open"
    assert issue.url == "https://github.com/mechanistic-health/platform/issues/42"
    assert issue.labels == ["codex:ready", "agent-task"]
    assert issue.assignee_id == "calvin-mechhealth"
    assert issue.assigned_to_worker == true
    assert %DateTime{} = issue.created_at
    assert %DateTime{} = issue.updated_at
  end

  test "fetch_candidate_issues polls configured GitHub repository and skips pull requests" do
    test_pid = self()

    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_endpoint: "https://api.github.com",
      tracker_api_token: "token",
      tracker_project_slug: nil,
      tracker_repository: "mechanistic-health/platform",
      tracker_required_labels: ["codex:ready"],
      tracker_active_states: ["open"],
      tracker_terminal_states: ["closed"]
    )

    Application.put_env(:symphony_elixir, :github_request_fun, fn method, path, opts ->
      send(test_pid, {:github_request, method, path, opts})

      {:ok,
       %{
         status: 200,
         body: [
           %{
             "number" => 7,
             "title" => "Runnable issue",
             "body" => "Do the thing.",
             "state" => "open",
             "html_url" => "https://github.com/mechanistic-health/platform/issues/7",
             "labels" => [%{"name" => "codex:ready"}],
             "created_at" => "2026-06-22T01:00:00Z",
             "updated_at" => "2026-06-22T01:00:00Z"
           },
           %{
             "number" => 8,
             "title" => "Pull request should be ignored",
             "state" => "open",
             "pull_request" => %{},
             "labels" => [%{"name" => "codex:ready"}]
           }
         ]
       }}
    end)

    assert {:ok, [issue]} = GitHubClient.fetch_candidate_issues()
    assert issue.id == "mechanistic-health/platform#7"

    assert_received {:github_request, :get, "/repos/mechanistic-health/platform/issues", opts}
    assert opts[:params][:state] == "open"
    assert opts[:params][:labels] == "codex:ready"
    assert opts[:params][:per_page] == 100
  end

  test "fetch_issue_states_by_ids refreshes GitHub issue state by normalized issue id" do
    test_pid = self()

    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_api_token: "token",
      tracker_project_slug: nil,
      tracker_repository: "mechanistic-health/platform",
      tracker_active_states: ["open"],
      tracker_terminal_states: ["closed"]
    )

    Application.put_env(:symphony_elixir, :github_request_fun, fn
      :get, "/repos/mechanistic-health/platform/issues/9", opts ->
        send(test_pid, {:github_request, :get, opts})

        {:ok,
         %{
           status: 200,
           body: %{
             "number" => 9,
             "title" => "Refresh me",
             "state" => "closed",
             "html_url" => "https://github.com/mechanistic-health/platform/issues/9",
             "labels" => []
           }
         }}

      :get, "/repos/mechanistic-health/platform/issues/404", _opts ->
        {:ok, %{status: 404, body: %{"message" => "Not Found"}}}
    end)

    assert {:ok, [issue]} =
             GitHubClient.fetch_issue_states_by_ids(["mechanistic-health/platform#9", "#404"])

    assert issue.id == "mechanistic-health/platform#9"
    assert issue.state == "closed"
    assert_received {:github_request, :get, opts}
    assert opts[:params] == %{}
  end

  test "create_comment and update_issue_state write through GitHub REST" do
    test_pid = self()

    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_api_token: "token",
      tracker_project_slug: nil,
      tracker_repository: "mechanistic-health/platform",
      tracker_active_states: ["open"],
      tracker_terminal_states: ["closed"]
    )

    Application.put_env(:symphony_elixir, :github_request_fun, fn
      :post, "/repos/mechanistic-health/platform/issues/10/comments", opts ->
        send(test_pid, {:github_comment, opts[:json]})
        {:ok, %{status: 201, body: %{}}}

      :patch, "/repos/mechanistic-health/platform/issues/10", opts ->
        send(test_pid, {:github_state, opts[:json]})
        {:ok, %{status: 200, body: %{}}}
    end)

    assert :ok = GitHubClient.create_comment("mechanistic-health/platform#10", "Symphony proof")
    assert :ok = GitHubClient.update_issue_state("mechanistic-health/platform#10", "Done")

    assert_received {:github_comment, %{"body" => "Symphony proof"}}
    assert_received {:github_state, %{"state" => "closed"}}
  end

  test "mark_blocked comments, adds blocked label, and removes ready labels" do
    test_pid = self()

    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_api_token: "token",
      tracker_project_slug: nil,
      tracker_repository: "mechanistic-health/platform",
      tracker_required_labels: ["codex:symphony-ready"],
      tracker_active_states: ["open"],
      tracker_terminal_states: ["closed"]
    )

    Application.put_env(:symphony_elixir, :github_request_fun, fn
      :post, "/repos/mechanistic-health/platform/issues/13/comments", opts ->
        send(test_pid, {:github_comment, opts[:json]})
        {:ok, %{status: 201, body: %{}}}

      :post, "/repos/mechanistic-health/platform/issues/13/labels", opts ->
        send(test_pid, {:github_add_labels, opts[:json]})
        {:ok, %{status: 200, body: %{}}}

      :delete, "/repos/mechanistic-health/platform/issues/13/labels/codex:symphony-ready", _opts ->
        send(test_pid, :github_remove_ready_label)
        {:ok, %{status: 200, body: %{}}}
    end)

    assert :ok = GitHubClient.mark_blocked("mechanistic-health/platform#13", "Invalid controls")

    assert_received {:github_comment, %{"body" => body}}
    assert body =~ "Invalid controls"
    assert_received {:github_add_labels, %{"labels" => ["codex:symphony-blocked"]}}
    assert_received :github_remove_ready_label
  end

  test "parse_issue_ref accepts full and default-repository issue references" do
    assert {:ok, {"mechanistic-health", "platform"}, 11} =
             GitHubClient.parse_issue_ref_for_test(
               "mechanistic-health/platform#11",
               {"other", "repo"}
             )

    assert {:ok, {"mechanistic-health", "platform"}, 12} =
             GitHubClient.parse_issue_ref_for_test("#12", {"mechanistic-health", "platform"})
  end
end
