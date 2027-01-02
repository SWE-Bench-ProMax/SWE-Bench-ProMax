# Repository Guide for Coding Agents

## Layout

- `data/swe-bench-promax.json`, `data/eval.json`: V1 dataset (170 tasks) and evaluation scripts.
- `data/v2/swe-bench-promax.json`, `data/v2/eval.json`, `data/v2/audit_tests/`: V2.1 dataset (80 tasks), evaluation scripts, and 36 behavioral/compiler audit suites (default in `run_mini_swe_agent.py` and `test_run.py`).
- `src/inference/run_mini_swe_agent.py`: Standard `mini-swe-agent` runner.
- `src/evaluation/test_run.py`: Docker-based offline evaluation harness (`--network none`).
- `docs/prompt-design.md`: Notes and concrete examples on task prompt design.

## Inspecting or Auditing Tasks

- Do not judge task completeness by comparing `problem_statement` against `test_patch` in isolation. ProMax tasks intentionally omit symbols and conventions that already exist in `base_commit` or follow sibling patterns in the repository (see `docs/prompt-design.md`).
- When verifying whether a tested symbol or requirement is inferable, inspect the repository at `base_commit` (via git checkout or `/testbed` inside the task's Docker image).
- Evaluation runs inside each task's Docker image with `--network none`; reference patches achieve 100% pass rate on the grading harness.
