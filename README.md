<div align="center">

# 🚀 SWE-Bench-ProMax

### A Continuously Updated Benchmark for Large-Scale Multilingual Code Refactoring

**[🏆 Leaderboard](https://swe-bench-promax.github.io/)** ·
**[📝 Blog](https://swe-bench-promax.github.io/#v2/blog)** ·
**[📄 Paper](https://arxiv.org/abs/2608.09802)** ·
**[📊 Dataset](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax)** ·
**[⚙️ Evaluation](#️-evaluation)** ·
**[📬 Contact](mailto:yuling.shi@sjtu.edu.cn)**

<br>

<a href="https://swe-bench-promax.github.io/"><img src="https://img.shields.io/badge/🏆%20Leaderboard-Live-2ea44f?style=for-the-badge" alt="Leaderboard"></a>
<a href="https://arxiv.org/abs/2608.09802"><img src="https://img.shields.io/badge/arXiv-2608.09802-b31b1b?style=for-the-badge&logo=arxiv&logoColor=white" alt="arXiv"></a>
<a href="https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax"><img src="https://img.shields.io/badge/🤗%20Dataset-SWE--Bench--ProMax-ffcc4d?style=for-the-badge" alt="Hugging Face Dataset"></a>
<img src="https://img.shields.io/badge/COLM-2026-4b44ce?style=for-the-badge" alt="COLM 2026">
<img src="https://img.shields.io/badge/Languages-7-0ea5e9?style=for-the-badge" alt="Languages">

</div>

---

**SWE-Bench-ProMax** is a multilingual benchmark for large-scale, cross-file code refactoring accepted to **COLM 2026**. Built from real-world GitHub issues created **after 2025 (V1)** and **after 2026 (V2)**, it minimizes contamination and evaluates agents inside isolated Docker environments (`--network none`).

**V2 (v2.0.1)** contains 80 manually reviewed tasks from post-2026 issues, each modifying at least 10 files (averaging 38.9 files and 2,536 changed lines, vs. 12.4 files and 516 lines in V1). V1 remains fully supported.

## 📈 V2 Results

<p align="center">
  <img src="assets/promax_v2_pareto_cost.png" alt="SWE-Bench-ProMax V2 (v2.0.1) Cost vs. Score Pareto Frontier" width="100%">
</p>

Explore interactive rankings, per-language breakdowns, and all **[2,160 evaluation trajectories](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories)** (available for download and analysis) on the **[Leaderboard](https://swe-bench-promax.github.io/)**.

**Submit to the leaderboard:** Evaluated a new model with a standard scaffold or built a better refactoring agent/method? Open a [GitHub issue / PR](https://github.com/SWE-Bench-ProMax/SWE-Bench-ProMax/issues) or [email us](mailto:yuling.shi@sjtu.edu.cn) to get listed.

> [!NOTE]
> **On prompt design:** Every V2 task is manually reviewed to stay close to realistic refactoring requests. We intentionally omit symbols and names that already exist in `base_commit` or follow repository conventions, since spelling out every inferable interface turns prompts into artificial checklists rather than real usage (see [Lies, Damned Lies, and AI Benchmarks](https://hamel.dev/blog/posts/benchmarks/)). In our evaluations, frontier models routinely infer these codebase-grounded names directly from the repository; see [Prompt Design Notes](docs/prompt-design.md) for concrete examples. We also greatly appreciate the community's thoughtful discussions and feedback, which help us keep refining the tasks over time.

## 📰 News

- **[2026-12]** 🚀 **V2.0.1, Leaderboard & Analysis Blog:** Thank you to the community for the thoughtful feedback! After careful review, we refined a few task descriptions and fixed an evaluation script issue, launched the interactive **[Leaderboard](https://swe-bench-promax.github.io/)** and detailed **[analysis blog](https://swe-bench-promax.github.io/#v2/blog)**, and released full multi-model **[trajectories](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax-Trajectories)** for open download and analysis.
- **[2026-12]** 🎉 **V2 released:** 80 post-2026 large-scale refactoring tasks across 7 languages.
- **[2026-07]** 🎉 Accepted to **COLM 2026**.
- **[Ongoing]** 🚧 Continuously updated for contamination resistance. Collaborations and feedback are welcome via [email](mailto:yuling.shi@sjtu.edu.cn) or GitHub issues.

## 📊 Dataset Overview

| Split | Instances | Issues Created | Data Files |
| --- | ---: | --- | --- |
| **V1** | 170 | after 2025 | `data/swe-bench-promax.json`, `data/eval.json` |
| **V2 (v2.0.1)** | 80 | after 2026 | `data/v2/swe-bench-promax.json`, `data/v2/eval.json` |

| Language | C | C++ | Go | Java | Python | Rust | TypeScript | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **V1** | 20 | 22 | 23 | 26 | 29 | 22 | 28 | **170** |
| **V2** | 10 | 7 | 10 | 9 | 14 | 9 | 21 | **80** |

**Repository layout:** `data/` (V1 & V2 instances and eval scripts), `src/inference/run_mini_swe_agent.py` ([mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) runner), `src/evaluation/test_run.py` (Docker evaluator), and `src/pipeline/` (data collection utilities).

## 🚀 Quick Start

```python
import json

# Use data/swe-bench-promax.json and data/eval.json for V1
with open("data/v2/swe-bench-promax.json", encoding="utf-8") as f:
    dataset = json.load(f)
with open("data/v2/eval.json", encoding="utf-8") as f:
    eval_scripts = json.load(f)

sample = dataset[0]
print(len(dataset), sample["instance_id"], len(eval_scripts[sample["instance_id"]]["eval_script"]))
```

## 🤖 Running an Agent

`src/inference/run_mini_swe_agent.py` runs `mini-swe-agent==2.4.6` against each task container (`--network none`, 12 GB RAM, 4 CPUs, 2-hour wall-clock limit) and exports `preds.json` (`git diff --binary` relative to `base_commit`):

```bash
pip install mini-swe-agent==2.4.6
export OPENAI_API_KEY=...                        # any litellm-supported provider
export OPENAI_BASE_URL=https://your-endpoint/v1  # optional for OpenAI-compatible endpoints

python src/inference/run_mini_swe_agent.py \
  --dataset data/v2/swe-bench-promax.json \
  --model openai/your-model \
  --workers 4 \
  --output runs/my_model
```

Use `--instance-ids ids.txt` for subsets, and `--time-limit`, `--step-limit`, or `--cost-limit` to adjust budgets. Completed instances are automatically skipped on rerun.

## ⚙️ Evaluation

Only Python 3 (stdlib) and Docker are required. Every task image bundles its dependency caches so evaluation runs offline with `--network none`:

```bash
python src/evaluation/test_run.py \
  --pred runs/my_model/preds.json \
  --golden data/v2/swe-bench-promax.json \
  --eval data/v2/eval.json \
  --output runs/my_model/pass_rate.json \
  --workers 4
```

Point `--golden` and `--eval` to `data/swe-bench-promax.json` and `data/eval.json` for V1. Predictions can be a JSON list (`[{"instance_id": "...", "model_patch": "..."}]`) or dict keyed by `instance_id`. Add `--cleanup` to remove images after grading or `--local-images-only` to use pre-pulled images.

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
