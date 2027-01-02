<div align="center">

# 🚀 SWE-Bench-ProMax

### A Continuously Updated Benchmark for Extreme-Scale Code Refactoring

**[🏆 Leaderboard](https://swe-bench-promax.github.io/)** ·
**[📝 Blog](https://swe-bench-promax.github.io/#v2/blog)** ·
**[📄 Paper](https://arxiv.org/abs/2608.09802)** ·
**[📊 Dataset](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax)** ·
**[⚙️ Evaluation](#evaluation)** ·
**[📬 Contact](mailto:yuling.shi@sjtu.edu.cn)**

<br>

<a href="https://swe-bench-promax.github.io/"><img src="https://img.shields.io/badge/🏆%20Leaderboard-Live-2ea44f?style=for-the-badge" alt="Leaderboard"></a>
<a href="https://arxiv.org/abs/2608.09802"><img src="https://img.shields.io/badge/arXiv-2608.09802-b31b1b?style=for-the-badge&logo=arxiv&logoColor=white" alt="arXiv"></a>
<a href="https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax"><img src="https://img.shields.io/badge/🤗%20Dataset-SWE--Bench--ProMax-ffcc4d?style=for-the-badge" alt="Hugging Face Dataset"></a>
<img src="https://img.shields.io/badge/COLM-2026-4b44ce?style=for-the-badge" alt="COLM 2026">
<img src="https://img.shields.io/badge/Languages-7-0ea5e9?style=for-the-badge" alt="Languages">

</div>

---

**SWE-Bench-ProMax** is a multilingual benchmark for extreme-scale code refactoring accepted to **COLM 2026**. Built from real-world GitHub issues created **from 2025 onward (V1)** and **in 2026 (V2)**, it minimizes contamination and evaluates agents inside isolated Docker environments (`--network none`).

**V2 (v2.1)** contains 80 manually reviewed tasks from 2026 issues, each modifying at least 10 files (averaging 38.9 files and 2,536 changed lines, vs. 12.4 files and 516 lines in V1), plus **36 manually reviewed behavioral and compiler audit suites** (`data/v2/audit_tests/`) added on top of the original repository PR tests. V1 remains fully supported.

## 📈 V2.1 Results

<p align="center">
  <img src="assets/promax_v21_audit_chart.png" alt="SWE-Bench-ProMax V2.1 Audited Pass Rate vs. Original PR Tests" width="100%">
</p>

Explore interactive rankings, per-language breakdowns, audit suites, and all **[2,400 evaluation trajectories](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories)** (10 configurations including Tencent Hy4) on the **[Leaderboard](https://swe-bench-promax.github.io/)** and **[V2.1 Audit Blog](https://swe-bench-promax.github.io/#v2/blog/v2-1-audit)**.

**Submit to the leaderboard:** Evaluated a new model with a standard scaffold or built a better refactoring agent/method? Open a [GitHub issue / PR](https://github.com/SWE-Bench-ProMax/SWE-Bench-ProMax/issues) or [email us](mailto:yuling.shi@sjtu.edu.cn) to get listed.

> [!NOTE]
> **On prompt design:** V2 prompts mirror real refactoring requests and omit symbols that already exist in `base_commit` or follow repository conventions (see [Lies, Damned Lies, and AI Benchmarks](https://hamel.dev/blog/posts/benchmarks/) and [Prompt Design Notes](docs/prompt-design.md)). When inspecting a task, check `base_commit` rather than comparing `problem_statement` against `test_patch` in isolation. Community feedback is always welcome.

## 📰 News

- **[2027-01]** 🔍 **V2.1 Audited Release:** We treat SWE-Bench-ProMax as a living, evolving benchmark. After auditing passing patches across 10 configurations (2,400 runs, including Tencent Hy4), we added **36 manually reviewed behavioral and compiler audit suites** (`data/v2/audit_tests/`, 100% reference-patch verified offline), published the **[V2.1 audit blog](https://swe-bench-promax.github.io/#v2/blog/v2-1-audit)** and **[audit explorer](https://swe-bench-promax.github.io/#v2/audit)**, and updated **[trajectories & pass labels](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories)**.
- **[2026-12]** 🚀 **V2.0.1, Leaderboard & Analysis Blog:** Thank you to the community for the thoughtful feedback! After careful review, we made minor clarifications to task descriptions and fixed an evaluation script issue, launched the interactive **[Leaderboard](https://swe-bench-promax.github.io/)** and detailed **[analysis blog](https://swe-bench-promax.github.io/#v2/blog/v2-0-1)**, and released full multi-model **[trajectories](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories)** for open download and analysis.
- **[2026-12]** 🎉 **V2 released:** 80 extreme-scale 2026 code refactoring tasks across 7 languages.
- **[2026-07]** 🎉 Accepted to **COLM 2026**.
- **[Ongoing]** 🚧 Continuously updated for contamination resistance. Collaborations and feedback are welcome via [email](mailto:yuling.shi@sjtu.edu.cn) or GitHub issues.

## 📊 Dataset Overview

| Split | Instances | Issues Created | Data Files |
| --- | ---: | --- | --- |
| **V1** | 170 | 2025-01 to 2026-01 | `data/swe-bench-promax.json`, `data/eval.json` |
| **V2 (v2.1)** | 80 | 2026-02 to 2026-08 | `data/v2/swe-bench-promax.json`, `data/v2/eval.json`, `data/v2/audit_tests/` (36 suites) |

| Language | C | C++ | Go | Java | Python | Rust | TypeScript | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **V1** | 20 | 22 | 23 | 26 | 29 | 22 | 28 | **170** |
| **V2** | 10 | 7 | 10 | 9 | 14 | 9 | 21 | **80** |

**Repository layout:** `data/` (V1 & V2 instances and eval scripts), `src/inference/run_mini_swe_agent.py` ([mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) runner), `src/evaluation/test_run.py` (Docker evaluator), and `src/pipeline/` (data collection utilities).

## 🚀 Quick Start

Both the agent runner and evaluator default to **V2.1** (80 tasks + all 36 audit suites). Run 1 task first to verify your API key and Docker setup:

```bash
pip install mini-swe-agent==2.4.6
export OPENAI_API_KEY=...                        # any litellm-supported provider
export OPENAI_BASE_URL=https://your-endpoint/v1  # optional for OpenAI-compatible endpoints

# 1. Run 1 task (smoke test)
python src/inference/run_mini_swe_agent.py --model openai/your-model --limit 1 --output runs/smoke

# 2. Grade it offline in Docker (auto-runs V2.1 audit suites)
python src/evaluation/test_run.py --pred runs/smoke/preds.json --output runs/smoke/pass_rate.json
```

## 🤖 Running the Full Benchmark

Remove `--limit 1` to run all 80 V2.1 tasks (`--network none`, 12 GB RAM, 4 CPUs, 2-hour wall-clock limit per task; completed instances are automatically skipped on rerun):

```bash
python src/inference/run_mini_swe_agent.py \
  --model openai/your-model \
  --workers 4 \
  --output runs/my_model
```

Use `--instance-ids ids.txt` for custom subsets, and `--time-limit`, `--step-limit`, or `--cost-limit` to adjust budgets. Official leaderboard entries average 3 independent runs (using separate `--output` folders).

<a id="evaluation"></a>
## ⚙️ Evaluation

Only Python 3 (stdlib) and Docker are required for all PR tests and 35 of the 36 V2.1 audit suites; 1 suite (`openmemind__memind-43`) runs TypeScript UI utility checks via a Linux host Node.js 22+ binary mounted read-only into the container. Every task image bundles its dependency caches so evaluation runs offline with `--network none`:

```bash
python src/evaluation/test_run.py \
  --pred runs/my_model/preds.json \
  --output runs/my_model/pass_rate.json \
  --workers 4
```

`test_run.py` automatically runs the 36 V2.1 audit suites alongside the PR tests and prints `Overall (V2.1 audited)`. Predictions can be a JSON list (`[{"instance_id": "...", "model_patch": "..."}]`) or dict keyed by `instance_id`. Add `--cleanup` to remove images after grading or `--local-images-only` to use pre-pulled images.

<details>
<summary>Advanced &amp; legacy options (V1, PR-test only, custom audit suites, Python loading)</summary>

- **Run V1 (170 tasks):** pass `--version v1` to `run_mini_swe_agent.py` and `test_run.py`.
- **Skip V2.1 audit suites:** pass `--no-audit` to `test_run.py` to run the PR-test baseline only (note: V2.1 also cleans untracked Go `*_test.go` files before Go test runs; see `data/v2/leaderboard_v2.1.json` for historical V2.0.1 vs. PR-test vs. V2.1 scores).
- **Custom audit suites:** pass `--audit-dir <dir>` to `test_run.py`.
- **Load in Python:**

```python
import json
with open("data/v2/swe-bench-promax.json", encoding="utf-8") as f:
    dataset = json.load(f)
with open("data/v2/eval.json", encoding="utf-8") as f:
    eval_scripts = json.load(f)
print(len(dataset), dataset[0]["instance_id"])
```

</details>

## 🗂️ Data Schema

- **`swe-bench-promax.json`**: `instance_id`, `repo`, `language`, `problem_statement`, `hints_text`, `base_commit`, `environment_setup_commit`, `patch`, `test_patch`, `image_name`, `working_dir`, `created_at`.
- **`eval.json`**: keyed by `instance_id`, each containing `instance_id` and `eval_script`.

## 📖 Citation

```bibtex
@inproceedings{shi2026swebench,
  title={{SWE}-Bench ProMax: Benchmarking Agents on Large-Scale Multilingual Code Refactoring},
  author={Yuling Shi and Jinghan Xu and Kelin Fu and Wenhao Zeng and Yingwei Ma and Shilin He and Lei Zhang and Yue Liu and Zelin Zhao and Terry Yue Zhuo and Jialun Cao and Siyu Ye and Tianyu Liu and Kai Cai and Shing-Chi Cheung and Xiaodong Gu},
  booktitle={Third Conference on Language Modeling},
  year={2026},
  url={https://openreview.net/forum?id=12gyjCxLXM}
}
```
