import os
import json
import uuid
import tempfile
import subprocess
import re
import argparse
import shlex
from concurrent.futures import ThreadPoolExecutor

LOCAL_IMAGES_ONLY = False
DOCKER_NETWORK = os.environ.get("PROMAX_DOCKER_NETWORK", "none")
# Per-container resource caps, so that a single test run cannot take all host memory and the
# caps match the ones the task images were validated under. Set to "" to disable.
DOCKER_MEMORY = os.environ.get("PROMAX_DOCKER_MEMORY", "12g")
DOCKER_CPUS = os.environ.get("PROMAX_DOCKER_CPUS", "4")
DOCKER_DNS = ()
OFFLINE_HOST_IPV4 = "172.17.0.2"
DOCKER_ENV = {
    # Eval images are expected to carry the dependency caches produced during
    # environment construction. These defaults make accidental runtime fetches
    # fail fast instead of silently depending on the evaluator's network.
    "PIP_NO_INDEX": "1",
    "UV_OFFLINE": "1",
    "CARGO_NET_OFFLINE": "true",
    "GOPROXY": "off",
    "GOSUMDB": "off",
    "npm_config_offline": "true",
    "pnpm_config_offline": "true",
    "YARN_ENABLE_NETWORK": "0",
    "COREPACK_ENABLE_DOWNLOAD_PROMPT": "0",
    "HF_HUB_OFFLINE": "1",
    "TRANSFORMERS_OFFLINE": "1",
    "HF_DATASETS_OFFLINE": "1",
}

def _build_parallelism():
    """Bound build and BLAS parallelism to the container's CPU share.

    `nproc` inside a container reports the host's core count, not the `--cpus`
    share, so a bare `make` or `cmake --build -j` fans out to the host width and
    exhausts the memory cap. Native-language tasks need an explicit bound.
    """
    try:
        cpus = max(1, int(float(DOCKER_CPUS)))
    except (TypeError, ValueError):
        cpus = 4
    jobs = str(max(1, cpus // 2))
    threads = str(max(1, min(4, cpus)))
    return {
        "MAKEFLAGS": f"-j{jobs}",
        "CMAKE_BUILD_PARALLEL_LEVEL": jobs,
        "CTEST_PARALLEL_LEVEL": jobs,
        "OMP_NUM_THREADS": threads,
        "OPENBLAS_NUM_THREADS": threads,
        "MKL_NUM_THREADS": threads,
    }

if DOCKER_CPUS:
    DOCKER_ENV.update(_build_parallelism())

MAX_RETRIES = 2
EVAL_TIMEOUT = 2400
_PROXY_ENV_KEYS = (
    "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
    "http_proxy", "https_proxy", "all_proxy", "no_proxy",
)

def create_temp_file(content, suffix="", prefix="tmp"):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', suffix=suffix, prefix=prefix, delete=False) as f:
        f.write(content)
        return f.name

def run_command(cmd, check=False, timeout=600):
    print(f"execute: {cmd}")
    try:
        result = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        if check and result.returncode != 0:
            print(f"Command failed with retcode {result.returncode}")
        return result, False
    except subprocess.TimeoutExpired as exc:
        print(f"CRITICAL ERROR: Command timed out after {timeout}s")
        stdout = _decode_timeout_stream(exc.stdout)
        stderr = _decode_timeout_stream(exc.stderr)
        timeout_msg = f"TIMEOUT AFTER {timeout}s"
        stderr = f"{stderr.rstrip()}\n{timeout_msg}" if stderr else timeout_msg
        return subprocess.CompletedProcess(cmd, 124, stdout=stdout, stderr=stderr), True


def _decode_timeout_stream(value) -> str:
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return str(value)


def _local_images_only_enabled() -> bool:
    return LOCAL_IMAGES_ONLY


def _local_image_exists(image_name: str) -> bool:
    result, _ = run_command(f"docker image inspect {image_name}", timeout=30)
    return result.returncode == 0


_OMNIGRIL_EXIT_RE = re.compile(r"OMNIGRIL_EXIT_CODE=(\d+)\s*$", re.MULTILINE)
_TEST_PATCH_APPLY_FAILED_MARKER = "OMNIGRIL_TEST_PATCH_APPLY_FAILED=1"


def _extract_omnigril_exit(text: str) -> int | None:
    match = _OMNIGRIL_EXIT_RE.search(text or "")
    return int(match.group(1)) if match else None


# ---------------------------------------------------------------------------
# Docker network/proxy configuration. Edit the constants above for defaults;
# proxy variables are copied from the host environment when present.
def _docker_network_flags() -> str:
    """Build network/proxy-related `docker run` flags from host settings."""
    flags = []
    if DOCKER_NETWORK:
        flags.append(f"--network {shlex.quote(DOCKER_NETWORK)}")
    for dns in DOCKER_DNS:
        if dns:
            flags.append(f"--dns {shlex.quote(dns)}")
    for key, val in DOCKER_ENV.items():
        if val:
            flags.append(f"-e {shlex.quote(f'{key}={val}')}")
    for key in _PROXY_ENV_KEYS:
        if os.environ.get(key):
            # `-e KEY` lets docker copy the value from the host environment,
            # avoiding shell quoting issues and keeping proxy secrets out of logs.
            flags.append(f"-e {key}")
    return " ".join(flags)


def _docker_resource_flags() -> str:
    """Memory / CPU caps for evaluation containers."""
    flags = []
    if DOCKER_MEMORY:
        # memory-swap equal to memory: no swap on top of the cap
        flags.append(f"--memory {shlex.quote(DOCKER_MEMORY)} --memory-swap {shlex.quote(DOCKER_MEMORY)}")
    if DOCKER_CPUS:
        flags.append(f"--cpus {shlex.quote(DOCKER_CPUS)}")
    return " ".join(flags)


def _docker_hostname(container_name: str) -> str:
    hostname = re.sub(r"[^A-Za-z0-9-]+", "-", container_name).strip("-").lower()
    if not hostname:
        hostname = "promax"
    return hostname[:63].rstrip("-") or "promax"


def _execution_info(reason: str, proc, apply_success: bool, apply_res=None) -> dict:
    stdout = proc.stdout if proc else ""
    stderr = proc.stderr if proc else ""
    return {
        "is_passed": False,
        "reason": reason,
        "stdout": stdout,
        "stderr": stderr,
        "returncode": proc.returncode if proc else 124,
        "script_exit_code": _extract_omnigril_exit(stdout + "\n" + stderr),
        "apply_err": apply_res.stderr if apply_res is not None and not apply_success else "",
    }


# ---------------------------------------------------------------------------
# Transient-failure retry
# ---------------------------------------------------------------------------
# A test that waits on a service it starts itself can hit a hard client-side
# handshake timeout while the container is still cold, before the assertions
# run. When a log matches one of these signatures, the whole patch (golden or
# model) is re-run up to MAX_RETRIES additional times.
_RETRY_PATTERNS = (
    r"initialize timeout: Elapsed",
    r"timeout: Elapsed\(\(\)\)",
)
_MAX_RETRIES = MAX_RETRIES


def _is_retryable_result(res) -> bool:
    """Return True if `res` matches a known transient failure worth retrying."""
    if not res:
        return False
    if res.get("reason") != "NON_ZERO_EXIT":
        return False
    blob = (res.get("stdout") or "") + "\n" + (res.get("stderr") or "")
    return any(re.search(p, blob) for p in _RETRY_PATTERNS)

# reason -> final_result. The eval script's exit status is authoritative; no
# repo-specific log parsing is used.
_REASON_TO_FINAL_RESULT = {
    "SUCCESS": "success",
    "APPLY_FAILED": "apply_failed",
    "TEST_PATCH_APPLY_FAILED": "test_patch_apply_failed",
    "TIMEOUT_APPLY": "timeout_apply",
    "TIMEOUT_EVAL": "timeout_eval",
    "NON_ZERO_EXIT": "non zero exit",
    "NEED_HUMAN_REVIEW": "need_human_review",
}


def _to_result_info(info: dict, reason_fallback: str) -> dict:
    """Normalize model/golden execution details for pass_rate.json."""
    reason = info.get("reason") if isinstance(info.get("reason"), str) else reason_fallback
    final_result = _REASON_TO_FINAL_RESULT.get(
        reason, reason.lower().replace(" ", "_") if reason else "not run"
    )
    raw_reason = reason.lower().replace(" ", "_") if reason else "not run"
    return {
        "final_result": final_result,
        "raw_reason": raw_reason,
        "eval_reason": raw_reason,
        "returncode": info.get("returncode"),
        "script_exit_code": info.get("script_exit_code"),
        "stdout": info.get("stdout", ""),
        "stderr": info.get("stderr", ""),
    }


def analyze_test_output(stdout: str, stderr: str, returncode: int, apply_success: bool, language: str = "", repo: str = ""):
    """Determine pass/fail from the eval script exit status."""
    if not apply_success:
        return False, "APPLY_FAILED"

    combined_raw = stdout + "\n" + stderr
    if _TEST_PATCH_APPLY_FAILED_MARKER in combined_raw:
        return False, "TEST_PATCH_APPLY_FAILED"

    script_exit_code = _extract_omnigril_exit(combined_raw)
    if script_exit_code is not None:
        if script_exit_code == 0 and returncode == 0:
            return True, "SUCCESS"
        return False, "NON_ZERO_EXIT"
    if returncode != 0:
        return False, "NON_ZERO_EXIT"
    return True, "SUCCESS"

def _host_node22_path():
    """Return host node binary path if Node 22+ is available (needed by memind-43 TS harness)."""
    import shutil
    node = shutil.which("node")
    if not node:
        return None
    try:
        out = subprocess.check_output([node, "-p", "process.versions.node.split('.')[0]"], text=True, timeout=5).strip()
        if int(out) >= 22:
            return os.path.realpath(node)
    except Exception:
        pass
    return None


def run_single_patch(container_name, image_name, patch_content, eval_script, language="", repo="", audit_script=None, mount_node=False):
    net_flags = _docker_network_flags()
    hostname = _docker_hostname(container_name)
    extra_mount = ""
    if mount_node:
        host_node = _host_node22_path()
        if host_node:
            extra_mount = f"-v {shlex.quote(host_node)}:/usr/local/bin/node:ro "
    run_command(
        f"docker run -d --name {container_name} "
        f"--hostname {shlex.quote(hostname)} "
        f"--add-host {shlex.quote(f'{hostname}:{OFFLINE_HOST_IPV4}')} "
        f"--add-host {shlex.quote(f'{hostname}:127.0.0.1')} "
        f"-e {shlex.quote(f'HOSTNAME={hostname}')} "
        f"{net_flags} "
        f"{_docker_resource_flags()} "
        f"{extra_mount}"
        f"{image_name} tail -f /dev/null"
    )
    
    apply_res = None
    eval_res = None
    apply_success = False

    try:
        repo_path = "/testbed"
        # This runner never places a test patch in the container: each eval script
        # carries its own and writes it out itself at grading time. Keeping the graded
        # tests out of the image is the image build's job, checked separately.

        # 1. Apply patch phase
        patch_file = create_temp_file(patch_content or "", suffix=".diff")
        run_command(f"docker cp {patch_file} {container_name}:/tmp/patch.diff")
        
        apply_cmd = f"docker exec -u root {container_name} bash -c 'cd {repo_path} && (git apply -v /tmp/patch.diff || patch -p1 < /tmp/patch.diff)'"
        apply_res, is_timeout = run_command(apply_cmd, timeout=60)
        if os.path.exists(patch_file): os.unlink(patch_file)
        
        if is_timeout: 
            return _execution_info("TIMEOUT_APPLY", apply_res, False, apply_res), None, "APPLY", False
        
        apply_success = (apply_res.returncode == 0)

        # 2. Evaluate phase
        eval_file = create_temp_file(eval_script, suffix=".sh")
        run_command(f"docker cp {eval_file} {container_name}:/tmp/evaluate.sh")
        eval_cmd = f"docker exec -u root {container_name} bash -c 'chmod a+r /tmp/evaluate.sh && bash /tmp/evaluate.sh'"
        eval_res, is_timeout = run_command(eval_cmd, timeout=EVAL_TIMEOUT)
        if os.path.exists(eval_file): os.unlink(eval_file)
        
        if is_timeout: 
            return _execution_info("TIMEOUT_EVAL", eval_res, apply_success, apply_res), None, "EVAL", apply_success

        # Analyze results from the eval script itself. The script's exit code
        # or OMNIGRIL_EXIT_CODE marker is authoritative.
        is_passed, reason = analyze_test_output(
            eval_res.stdout, eval_res.stderr, eval_res.returncode, apply_success,
            language=language, repo=repo,
        )

        audit_passed = None
        audit_reason = None
        audit_rc = None
        audit_stdout = ""
        audit_stderr = ""
        if audit_script:
            if is_passed:
                infra_failed = False
                if mount_node:
                    chk_res, _ = run_command(
                        f"docker exec -u root {container_name} bash -c "
                        f"'for d in /usr/local/bin /usr/bin /opt/node/bin; do [ -d \"$d\" ] && PATH=\"$d:$PATH\"; done; "
                        f"node -p \"process.versions.node.split(\\\".\\\")[0]\"'",
                        timeout=15,
                    )
                    try:
                        node_major = int((chk_res.stdout or "").strip().splitlines()[-1]) if chk_res.returncode == 0 else 0
                    except Exception:
                        node_major = 0
                    if node_major < 22:
                        audit_passed = None
                        audit_reason = "INFRA_ERROR_MISSING_NODE22"
                        audit_rc = chk_res.returncode
                        audit_stderr = (
                            f"Host Node 22+ is required inside container for openmemind__memind-43 "
                            f"(found major={node_major}; stderr={(chk_res.stderr or '').strip()})"
                        )
                        infra_failed = True
                if not infra_failed:
                    audit_file = create_temp_file(audit_script, suffix=".sh")
                    try:
                        cp_res, cp_to = run_command(
                            f"docker cp {shlex.quote(audit_file)} {container_name}:/tmp/audit_v21.sh",
                            timeout=30,
                        )
                        if cp_to or cp_res.returncode != 0:
                            audit_passed = None
                            audit_reason = "INFRA_ERROR_COPY"
                            audit_rc = cp_res.returncode
                            audit_stderr = cp_res.stderr
                        else:
                            chmod_res, chmod_to = run_command(
                                f"docker exec -u root {container_name} chmod a+rx /tmp/audit_v21.sh",
                                timeout=30,
                            )
                            if chmod_to or chmod_res.returncode != 0:
                                audit_passed = None
                                audit_reason = "INFRA_ERROR_CHMOD"
                                audit_rc = chmod_res.returncode
                                audit_stderr = chmod_res.stderr
                            else:
                                audit_cmd = f"docker exec -u root {container_name} bash /tmp/audit_v21.sh"
                                audit_res, audit_timeout = run_command(audit_cmd, timeout=EVAL_TIMEOUT)
                                audit_stdout = audit_res.stdout
                                audit_stderr = audit_res.stderr
                                audit_rc = audit_res.returncode
                                if audit_timeout:
                                    audit_passed = False
                                    audit_reason = "TIMEOUT_AUDIT"
                                elif audit_res.returncode == 0:
                                    audit_passed = True
                                    audit_reason = "AUDIT_PASS"
                                else:
                                    audit_passed = False
                                    audit_reason = "AUDIT_FAIL"
                    finally:
                        if os.path.exists(audit_file):
                            os.unlink(audit_file)
            else:
                audit_passed = False
                audit_reason = "SKIPPED_ORIG_FAIL"

        return {
            "is_passed": is_passed,
            "reason": reason,
            "stdout": eval_res.stdout,
            "stderr": eval_res.stderr,
            "returncode": eval_res.returncode,
            "script_exit_code": _extract_omnigril_exit(eval_res.stdout + "\n" + eval_res.stderr),
            "apply_err": apply_res.stderr if not apply_success else "",
            "audit_passed": audit_passed,
            "audit_reason": audit_reason,
            "audit_returncode": audit_rc,
            "audit_stdout": audit_stdout,
            "audit_stderr": audit_stderr,
        }, None, False, apply_success

    finally:
        subprocess.run(f"docker rm -f {container_name}", shell=True, capture_output=True)

def _run_single_patch_with_retry(role, image_name, patch_content, eval_script, language, repo, audit_script=None, mount_node=False):
    """Run `run_single_patch` and transparently retry on known transient failures.

    `role` is a short prefix used for the container name ("m" / "g"). A fresh
    uuid suffix is generated per attempt so retried runs use a clean container.
    """
    last = (None, None, False, False)
    for attempt in range(_MAX_RETRIES + 1):
        container_name = f"{role}_{uuid.uuid4().hex[:6]}"
        res, err, timeout_loc, app = run_single_patch(
            container_name, image_name, patch_content, eval_script,
            language=language, repo=repo, audit_script=audit_script, mount_node=mount_node,
        )
        last = (res, err, timeout_loc, app)
        if timeout_loc:
            return last
        if not _is_retryable_result(res):
            return last
        if attempt < _MAX_RETRIES:
            print(
                f"[retry] role={role} attempt {attempt + 1}/"
                f"{_MAX_RETRIES} hit a transient-failure pattern, retrying..."
            )
    return last


def _process_one_instance(job):
    """Process a single instance: pull image, run model/golden patch, return (instance_id, result_dict)."""
    instance_id, item, eval_script, golden_patch, cleanup, language, repo, image_name, audit_script, audit_dir_enabled = job
    print(f"Processing {instance_id}...")
    mount_node = bool(audit_script and instance_id == "openmemind__memind-43")

    try:
        if _local_images_only_enabled():
            if not _local_image_exists(image_name):
                raise RuntimeError(
                    f"LOCAL_IMAGES_ONLY is enabled but image is missing locally: {image_name}"
                )
            print(f"Using local image {image_name}")
        else:
            # Pull image
            _, is_pull_timeout = run_command(f'docker pull {image_name}', timeout=300)

        # Run model patch (with transient-failure retry)
        m_res, m_err, m_timeout_loc, m_app = _run_single_patch_with_retry(
            "m", image_name, item.get('model_patch'), eval_script,
            language=language, repo=repo, audit_script=audit_script, mount_node=mount_node,
        )
        # Run golden patch (with transient-failure retry)
        g_res, g_err, g_timeout_loc, g_app = _run_single_patch_with_retry(
            "g", image_name, golden_patch, eval_script,
            language=language, repo=repo, audit_script=audit_script, mount_node=mount_node,
        )

    finally:
        if cleanup:
            run_command(f"docker rmi {image_name}", timeout=60)

    # Aggregate status
    timeout_at = m_timeout_loc or g_timeout_loc or False
    m_passed = m_res["is_passed"] if m_res else False
    g_passed = g_res["is_passed"] if g_res else False

    m_stdout = m_res["stdout"] if m_res else ""
    m_stderr = m_res["stderr"] if m_res else ""
    g_stdout = g_res["stdout"] if g_res else ""
    g_stderr = g_res["stderr"] if g_res else ""

    m_reason = m_res["reason"] if m_res else m_err
    g_reason = g_res["reason"] if g_res else g_err

    is_match = ((m_stdout == g_stdout) and (m_stderr == g_stderr) and (m_reason == g_reason))

    apply_fail = m_res["apply_err"] if m_res else ""

    if not timeout_at and not apply_fail:
        if is_match:
            m_passed = True
            g_passed = True
            m_reason = "SUCCESS"
            g_reason = "SUCCESS"
        elif g_reason != "SUCCESS" and m_reason == g_reason:
            m_reason = "NEED_HUMAN_REVIEW"
            g_reason = "NEED_HUMAN_REVIEW"

    # Keep the model/golden shape stable for downstream pass_rate consumers.
    model_info = (
        m_res
        if m_res
        else {"reason": m_err, "stdout": m_stdout, "stderr": m_stderr, "apply_err": ""}
    )
    golden_info = (
        g_res
        if g_res
        else {"reason": g_err, "stdout": g_stdout, "stderr": g_stderr, "apply_err": ""}
    )
    model_parsed = _to_result_info(model_info, m_err or "")
    golden_parsed = _to_result_info(golden_info, g_err or "")
    passed = model_parsed["final_result"] == "success" and golden_parsed["final_result"] == "success"

    result = {
        "instance_id": instance_id,
        "language": language,
        "passed": passed,
        "model": model_parsed,
        "golden": golden_parsed,
    }
    if audit_script is not None:
        m_aud = m_res.get("audit_passed") if m_res else None
        g_aud = g_res.get("audit_passed") if g_res else None
        m_aud_reason = m_res.get("audit_reason") if m_res else None
        g_aud_reason = g_res.get("audit_reason") if g_res else None
        m_infra = str(m_aud_reason or "").startswith("INFRA_ERROR")
        g_infra = str(g_aud_reason or "").startswith("INFRA_ERROR")

        if passed and (g_infra or m_infra):
            audit_status = "INVALID_INFRA"
            result["audit_pass"] = None
            result["final_pass"] = None
        elif passed and g_aud is not True:
            audit_status = "INVALID_GOLDEN_AUDIT"
            result["audit_pass"] = None
            result["final_pass"] = None
        elif not passed:
            audit_status = "SKIPPED_ORIG_FAIL"
            result["audit_pass"] = False
            result["final_pass"] = False
        elif m_aud is True:
            audit_status = "PASS"
            result["audit_pass"] = True
            result["final_pass"] = True
        else:
            audit_status = "FAIL_AUDIT"
            result["audit_pass"] = False
            result["final_pass"] = False

        result["audit"] = {
            "audit_applicable": True,
            "audit_executed": bool(passed),
            "audit_status": audit_status,
            "model_audit_passed": m_aud,
            "model_audit_reason": m_aud_reason,
            "model_audit_returncode": m_res.get("audit_returncode") if m_res else None,
            "golden_audit_passed": g_aud,
            "golden_audit_reason": g_aud_reason,
            "golden_audit_returncode": g_res.get("audit_returncode") if g_res else None,
            "model_audit_tail": ((m_res.get("audit_stdout", "") + "\n" + m_res.get("audit_stderr", "")) if m_res else "")[-2000:],
            "golden_audit_tail": ((g_res.get("audit_stdout", "") + "\n" + g_res.get("audit_stderr", "")) if g_res else "")[-2000:],
        }
    elif audit_dir_enabled:
        result["audit_pass"] = passed
        result["final_pass"] = passed
        result["audit"] = {
            "audit_applicable": False,
            "audit_executed": False,
            "audit_status": "NOT_APPLICABLE",
        }
    return (instance_id, result)


def _resolve_audit_dir(eval_path, audit_dir=None, no_audit=False):
    """Resolve the audit script directory.

    - If `no_audit` and `audit_dir` are both set, fail fast.
    - If `audit_dir` is explicitly provided, validate it fail-closed.
    - If neither is provided, auto-detect a sibling `audit_tests/` directory
      next to `eval_path` (so V2 evaluations run the V2.1 suites by default,
      while V1 evaluations without a sibling `audit_tests/` run PR tests only).
    """
    if no_audit and audit_dir is not None:
        raise ValueError("Cannot combine --no-audit with --audit-dir")
    if no_audit:
        return None, [], False

    auto_detected = False
    if audit_dir is None:
        sibling = os.path.join(os.path.dirname(os.path.abspath(eval_path)), "audit_tests")
        if os.path.isdir(sibling):
            scripts = sorted(f for f in os.listdir(sibling) if f.endswith(".sh"))
            if scripts:
                audit_dir = sibling
                auto_detected = True

    if audit_dir is not None:
        if not os.path.isdir(audit_dir):
            raise FileNotFoundError(f"--audit-dir does not exist or is not a directory: {audit_dir}")
        available_audit_scripts = sorted(f for f in os.listdir(audit_dir) if f.endswith(".sh"))
        if not available_audit_scripts:
            raise ValueError(f"--audit-dir contains no .sh audit scripts: {audit_dir}")
        return audit_dir, available_audit_scripts, auto_detected

    return None, [], False


def stat_pass_rate(pred_path, golden_path, eval_path, output_path, workers=1, cleanup=False, local_images_only=False, audit_dir=None, no_audit=False):
    global LOCAL_IMAGES_ONLY
    LOCAL_IMAGES_ONLY = local_images_only

    with open(pred_path, 'r', encoding='utf-8') as f: pred_data = json.load(f)
    with open(golden_path, 'r', encoding='utf-8') as f: golden_list = json.load(f)
    with open(eval_path, 'r', encoding='utf-8') as f: eval_data = json.load(f)

    # preds is the driving table: normalize it to a list of entries.
    if isinstance(pred_data, dict):
        pred_entries = list(pred_data.values())
    else:
        pred_entries = pred_data if isinstance(pred_data, list) else []

    # golden is looked up by instance_id; both list and dict forms are accepted.
    if isinstance(golden_list, dict):
        golden_lookup = golden_list
        golden_entries = list(golden_list.values())
    else:
        golden_entries = golden_list or []
        golden_lookup = {it["instance_id"]: it for it in golden_entries if it.get("instance_id") is not None}

    lang_map = {it["instance_id"]: it.get("language", "unknown") or "unknown" for it in golden_entries}
    repo_map = {it["instance_id"]: it.get("repo", "") or "" for it in golden_entries}

    audit_dir, available_audit_scripts, auto_detected = _resolve_audit_dir(
        eval_path, audit_dir=audit_dir, no_audit=no_audit
    )
    if auto_detected:
        print(f"[audit] Auto-detected audit directory next to --eval: {audit_dir} (pass --no-audit to run PR tests only)")

    jobs = []
    matched_audit_count = 0
    for item in pred_entries:
        instance_id = item.get("instance_id")
        if instance_id is None:
            continue
        golden_entry = golden_lookup.get(instance_id)
        if golden_entry is None:
            continue  # present in preds but not in golden: skip
        eval_script = eval_data.get(instance_id, {}).get('eval_script', "")
        golden_patch = golden_entry.get('patch')
        language = lang_map.get(instance_id, "")
        repo = repo_map.get(instance_id, "")
        image_name = golden_entry.get("image_name") or f"key4127/refactor-dockerhub:{instance_id}"
        audit_script = None
        if audit_dir:
            ap = os.path.join(audit_dir, f"{instance_id}.sh")
            if os.path.isfile(ap):
                with open(ap, 'r', encoding='utf-8') as af:
                    audit_script = af.read()
                if not audit_script.strip():
                    raise ValueError(f"Audit script is empty: {ap}")
                matched_audit_count += 1
        jobs.append((instance_id, item, eval_script, golden_patch, cleanup, language, repo, image_name, audit_script, bool(audit_dir)))

    if audit_dir is not None:
        print(f"[audit] Loaded {matched_audit_count} matching audit scripts from {audit_dir} ({len(available_audit_scripts)} .sh files available)")

    if workers <= 1:
        results_list = [_process_one_instance(job)[1] for job in jobs]
    else:
        with ThreadPoolExecutor(max_workers=workers) as executor:
            # map preserves job order
            results_list = [result for _, result in executor.map(_process_one_instance, jobs)]

    with open(output_path, 'w', encoding='utf-8') as f:
        json.dump(results_list, f, indent=2, ensure_ascii=False)

    # Print pass rate summary
    print_pass_rate_summary(results_list, lang_map, expected_total=len(golden_lookup))


def _get_golden_result(r):
    """Return the golden result string, lowercased."""
    if "golden" in r:
        return r["golden"]["final_result"]
    if "golden_info" in r:
        return r["golden_info"].get("reason", "").lower()
    return ""


def _get_model_result(r):
    """Return the model result string."""
    if "model" in r:
        return r["model"]["final_result"]
    if "model_info" in r:
        return r["model_info"].get("reason", "")
    return ""


def _is_passed(r):
    """Return whether this entry passed."""
    if "passed" in r:
        return r["passed"]
    if "model_info" in r:
        return r["model_info"].get("passed", False)
    return False


def _normalize_result(reason: str) -> str:
    return (reason or "").strip().lower()


def print_pass_rate_summary(results_list, lang_map, expected_total=None):
    total_instances = len(results_list)
    golden_success_results = [
        r for r in results_list
        if _normalize_result(_get_golden_result(r)) == "success"
    ]
    total = len(golden_success_results)
    if total == 0:
        print("\nNo results to summarize.")
        return

    passed = sum(1 for r in golden_success_results if _is_passed(r))
    has_audit = any("audit_pass" in r for r in results_list)
    valid_audit_results = [r for r in golden_success_results if r.get("audit_pass") is not None] if has_audit else []
    invalid_audit_results = [r for r in golden_success_results if r.get("audit_pass") is None] if has_audit else []
    audit_passed = sum(1 for r in valid_audit_results if r.get("audit_pass") is True) if has_audit else None
    applied_audit_suites = sum(1 for r in golden_success_results if (r.get("audit") or {}).get("audit_applicable")) if has_audit else 0
    model_passed = sum(
        1 for r in results_list if _normalize_result(_get_model_result(r)) == "success"
    )

    print(f"\n{'='*60}")
    print(f"  Overall (PR tests):         {passed}/{total} passed ({100 * passed / total:.1f}%)")
    if has_audit:
        v_tot = len(valid_audit_results)
        v_pct = (100 * audit_passed / v_tot) if v_tot else 0.0
        print(f"  Overall (V2.1 audited):     {audit_passed}/{v_tot} passed ({v_pct:.1f}%)")
        print(f"  Audit suites matched:       {applied_audit_suites}/{total}")
        if invalid_audit_results:
            print(f"  WARNING invalid audits:     {len(invalid_audit_results)} (excluded from V2.1 rate; see audit_status)")
    inst_label = f"{total_instances}/{expected_total}" if expected_total is not None else f"{total_instances}"
    print(f"  Instances:                  {inst_label}")
    print(
        f"  Model success:              {model_passed}/{total_instances} "
        f"({100 * model_passed / total_instances:.1f}%)"
    )
    print(
        f"  Golden success:             {total}/{total_instances} "
        f"({100 * total / total_instances:.1f}%)"
    )
    print(f"{'='*60}")

    lang_stats = {}
    for r in golden_success_results:
        lang = lang_map.get(r["instance_id"], "unknown")
        stats = lang_stats.setdefault(lang, {"total": 0, "passed": 0, "audit_total": 0, "audit_passed": 0})
        stats["total"] += 1
        if _is_passed(r):
            stats["passed"] += 1
        if has_audit and r.get("audit_pass") is not None:
            stats["audit_total"] += 1
            if r.get("audit_pass") is True:
                stats["audit_passed"] += 1

    if has_audit:
        print(f"  {'Language':<15} {'PR Pass':>8} {'V2.1 Pass':>10} {'Total':>8} {'V2.1 Rate':>10}")
        print(f"  {'-'*15} {'-'*8} {'-'*10} {'-'*8} {'-'*10}")
        for lang in sorted(lang_stats, key=lambda l: -lang_stats[l]["total"]):
            s = lang_stats[lang]
            rate = 100 * s["audit_passed"] / s["audit_total"] if s["audit_total"] else 0
            print(f"  {lang:<15} {s['passed']:>8} {s['audit_passed']:>10} {s['audit_total']:>8} {rate:>9.1f}%")
    else:
        print(f"  {'Language':<15} {'Passed':>8} {'Total':>8} {'Rate':>8}")
        print(f"  {'-'*15} {'-'*8} {'-'*8} {'-'*8}")
        for lang in sorted(lang_stats, key=lambda l: -lang_stats[l]["total"]):
            s = lang_stats[lang]
            rate = 100 * s["passed"] / s["total"] if s["total"] else 0
            print(f"  {lang:<15} {s['passed']:>8} {s['total']:>8} {rate:>7.1f}%")

    model_reason_counts = {}
    golden_reason_counts = {}
    for r in results_list:
        model_reason = _get_model_result(r) or "unknown"
        golden_reason = _get_golden_result(r) or "unknown"
        model_reason_counts[model_reason] = model_reason_counts.get(model_reason, 0) + 1
        golden_reason_counts[golden_reason] = golden_reason_counts.get(golden_reason, 0) + 1

    print(f"\n  Model results ({total_instances} instances):")
    for reason, count in sorted(model_reason_counts.items(), key=lambda x: -x[1]):
        pct = 100 * count / total_instances
        print(f"    {reason:<25} {count:>4} ({pct:.1f}%)")

    print(f"\n  Golden results ({total_instances} instances):")
    for reason, count in sorted(golden_reason_counts.items(), key=lambda x: -x[1]):
        pct = 100 * count / total_instances
        print(f"    {reason:<25} {count:>4} ({pct:.1f}%)")
    print(f"{'='*60}")


def _resolve_split_paths(version, golden_path, eval_path):
    """Resolve default golden/eval paths for v2 (default) or v1."""
    if version == "v1":
        default_golden = "./data/swe-bench-promax.json"
        default_eval = "./data/eval.json"
    else:
        default_golden = "./data/v2/swe-bench-promax.json"
        default_eval = "./data/v2/eval.json"
    return golden_path or default_golden, eval_path or default_eval


def main():
    parser = argparse.ArgumentParser(description='Evaluate model patches against golden patches and report pass rate')
    parser.add_argument('--pred', '-p', default='./preds.json', help='Predictions JSON path (default: ./preds.json)')
    parser.add_argument('--version', choices=['v2', 'v1'], default='v2', help='Benchmark split (default: v2, which auto-runs V2.1 audit suites)')
    parser.add_argument('--golden', '-g', default=None, help='Golden patches JSON path (overrides --version)')
    parser.add_argument('--eval', '-e', default=None, help='Eval scripts JSON path (overrides --version)')
    parser.add_argument('--output', '-o', default='./pass_rate.json', help='Output results JSON path (default: ./pass_rate.json)')
    parser.add_argument('--audit-dir', default=None, help='Optional directory of V2.1 additive audit scripts (default: auto-detect sibling audit_tests/ next to --eval unless --no-audit is set)')
    parser.add_argument('--no-audit', action='store_true', help='Disable automatic V2.1 audit suites and run PR tests only')
    parser.add_argument('--workers', '-w', type=int, default=1, help='Number of parallel workers (default: 1)')
    parser.add_argument('--cleanup', action='store_true', help='Remove docker images after evaluation (default: keep)')
    parser.add_argument('--local-images-only', action='store_true', help='Use local images and skip docker pull')
    args = parser.parse_args()
    golden_path, eval_path = _resolve_split_paths(args.version, args.golden, args.eval)
    stat_pass_rate(
        args.pred,
        golden_path,
        eval_path,
        args.output,
        workers=args.workers,
        cleanup=args.cleanup,
        local_images_only=args.local_images_only,
        audit_dir=args.audit_dir,
        no_audit=args.no_audit,
    )


if __name__ == '__main__':
    main()
