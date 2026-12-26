# Prompt Design Notes

Every SWE-Bench-ProMax V2 task is manually reviewed to reflect realistic, cross-file refactoring requests. Rather than turning prompts into artificial symbol checklists, we intentionally omit interface or type names that follow directly from the task description or existing repository conventions (see [Lies, Damned Lies, and AI Benchmarks](https://hamel.dev/blog/posts/benchmarks/)).

Below are two representative examples from our V2.0.1 evaluation across 6 model families (9 configurations x 3 runs = 27 runs total). All patches and trajectories are publicly available on [Hugging Face](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories) and the [Leaderboard](https://swe-bench-promax.github.io/).

## 1. Inferring from the Task Description: `MutableSafeURL`

- **Task:** `cli__cli-c_0c2eea6`
- **Prompt excerpt:** *"It should expose a `SafeURL` interface with `String() string`, mutable and immutable implementations..."*
- **Observed across all runs:** Even though `MutableSafeURL` does not exist in `base_commit`, **27 / 27 runs across all 6 model families** independently defined both `MutableSafeURL` and `ImmutableSafeURL`.

## 2. Inferring from Repository Conventions: `RootlyTaskData`

- **Task:** `apache__devlake-8877`
- **Repository precedent:** Existing plugins in `base_commit` consistently follow the `<Plugin>TaskData` pattern:
  - [`GithubTaskData`](https://github.com/apache/incubator-devlake/blob/420e494b4ede9a16c4bfb59de099c797bcd7f5f1/backend/plugins/github/tasks/task_data.go)
  - [`GitlabTaskData`](https://github.com/apache/incubator-devlake/blob/420e494b4ede9a16c4bfb59de099c797bcd7f5f1/backend/plugins/gitlab/tasks/task_data.go)
  - [`JiraTaskData`](https://github.com/apache/incubator-devlake/blob/420e494b4ede9a16c4bfb59de099c797bcd7f5f1/backend/plugins/jira/tasks/task_data.go)
- **Observed across all runs:** When asked to add a new Rootly plugin, **27 / 27 runs across all 6 model families** inferred `RootlyTaskData` directly from sibling plugins (and 4 model families passed the full end-to-end plugin test suite).

---

We always appreciate thoughtful community feedback. If you find a requirement that is genuinely ambiguous or uninferable from the repository, please open a GitHub issue so we can inspect and refine it.
