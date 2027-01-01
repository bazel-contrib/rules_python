"""Tests for workflow script permissions and reusable workflow hierarchies."""

from __future__ import annotations

import stat
from pathlib import Path

import bazel_runfiles
import yaml


def test_py_files_with_shebangs_are_executable():
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"
    py_files = list(workflows_dir.glob("*.py"))

    assert len(py_files) > 0, f"No Python files found in {workflows_dir}"

    for py_file in py_files:
        lines = py_file.read_text(encoding="utf-8", errors="ignore").splitlines()
        first_line = lines[0] if lines else ""
        if first_line.startswith("#!"):
            mode = py_file.stat().st_mode
            is_executable = bool(mode & stat.S_IXUSR)
            assert is_executable, (
                f"{py_file.name} has a shebang ('{first_line}') but does not "
                f"have executable (+x) permissions (mode: {oct(mode)})"
            )


def _parse_permissions(perms: object) -> dict[str, str] | None:
    if perms is None:
        return None
    if isinstance(perms, str):
        if perms == "read-all":
            return {"_all": "read"}
        if perms == "write-all":
            return {"_all": "write"}
        return {}
    if isinstance(perms, dict):
        return {str(k): str(v) for k, v in perms.items()}
    return {}


def test_reusable_workflow_permissions_hierarchy():
    """Validates that calling workflows grant sufficient permissions."""
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"
    workflow_files = list(workflows_dir.glob("*.yaml")) + list(
        workflows_dir.glob("*.yml")
    )

    assert len(workflow_files) > 0, f"No workflow files found in {workflows_dir}"

    permission_levels = {
        "none": 0,
        "read": 1,
        "write": 2,
    }

    workflows_data = {}
    for wf_file in workflow_files:
        content = yaml.safe_load(wf_file.read_text(encoding="utf-8"))
        if isinstance(content, dict):
            workflows_data[wf_file.name] = content

    for caller_name, caller_content in workflows_data.items():
        caller_wf_perms = _parse_permissions(caller_content.get("permissions"))
        jobs = caller_content.get("jobs", {})
        if not isinstance(jobs, dict):
            continue

        for job_name, job_config in jobs.items():
            if not isinstance(job_config, dict):
                continue

            uses = job_config.get("uses")
            if not uses or not isinstance(uses, str):
                continue

            callee_filename = Path(uses).name
            if callee_filename not in workflows_data:
                # External workflow or not in local .github/workflows
                continue

            callee_content = workflows_data[callee_filename]
            callee_wf_perms = _parse_permissions(callee_content.get("permissions"))
            if callee_wf_perms is None:
                # Callee does not define top-level permissions; inherits caller
                continue

            job_perms = _parse_permissions(job_config.get("permissions"))
            effective_caller_perms = (
                job_perms if job_perms is not None else caller_wf_perms
            )

            if effective_caller_perms is None:
                # Caller does not define permissions; uses repo defaults
                continue

            caller_all = effective_caller_perms.get("_all")

            if "_all" in callee_wf_perms:
                required_level = callee_wf_perms["_all"]
                available_level = caller_all or "none"
                req_val = permission_levels.get(required_level, 0)
                avail_val = permission_levels.get(available_level, 0)
                assert avail_val >= req_val, (
                    f"In {caller_name} job '{job_name}': calling "
                    f"'{callee_filename}' requires '{required_level}-all', "
                    f"but caller only allows '{available_level}'."
                )

            for scope, required_level in callee_wf_perms.items():
                if scope == "_all":
                    continue

                if caller_all:
                    available_level = caller_all
                else:
                    available_level = effective_caller_perms.get(scope, "none")

                req_val = permission_levels.get(required_level, 0)
                avail_val = permission_levels.get(available_level, 0)

                assert avail_val >= req_val, (
                    f"In {caller_name} job '{job_name}': calling "
                    f"'{callee_filename}' requires "
                    f"'{scope}: {required_level}', but caller only allows "
                    f"'{scope}: {available_level}'."
                )


def test_on_comment_report_failure_needs_all_jobs():
    """Validates that report_failure in on_comment.yaml depends on all action jobs."""
    rf = bazel_runfiles.CreateOrRaise()
    on_comment_path = rf.root() / "rules_python/.github/workflows/on_comment.yaml"
    content = yaml.safe_load(on_comment_path.read_text(encoding="utf-8"))
    jobs = content["jobs"]
    assert "report_failure" in jobs

    report_failure_needs = set(jobs["report_failure"]["needs"])
    expected_needs = set(jobs.keys()) - {"noop", "report_failure"}
    assert report_failure_needs == expected_needs


def test_publish_bcr_splits_module_prs():
    """Validates that publish.yml publishes each module root in a separate job."""
    rf = bazel_runfiles.CreateOrRaise()
    publish_path = rf.root() / "rules_python/.github/workflows/publish.yml"
    bcr_config_path = rf.root() / "rules_python/.bcr/config.yml"

    publish_content = yaml.safe_load(publish_path.read_text(encoding="utf-8"))
    bcr_config = yaml.safe_load(bcr_config_path.read_text(encoding="utf-8"))

    jobs = publish_content["jobs"]
    assert set(jobs.keys()) == {"publish", "publish_gazelle", "publish_sphinxdocs"}

    def _parse_module_roots(job: dict) -> list[str]:
        raw = job["with"]["module_roots"]
        return [line.strip() for line in raw.splitlines() if line.strip()]

    publish_roots = _parse_module_roots(jobs["publish"])
    gazelle_roots = _parse_module_roots(jobs["publish_gazelle"])
    sphinxdocs_roots = _parse_module_roots(jobs["publish_sphinxdocs"])

    assert publish_roots == ["."]
    assert gazelle_roots == ["gazelle"]
    assert sphinxdocs_roots == ["sphinxdocs"]
    assert (set(publish_roots) | set(gazelle_roots) | set(sphinxdocs_roots)) == set(
        bcr_config["moduleRoots"]
    )


def test_release_workflows_dispatch_on_target_ref():
    """Validates that post-branch release steps in on_comment.yaml use workflow_dispatch."""
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"

    on_comment = yaml.safe_load(
        (workflows_dir / "on_comment.yaml").read_text(encoding="utf-8")
    )
    assert "release_branch" in on_comment["jobs"]["parse_comment"]["outputs"]

    branch_dispatched_jobs = {
        # keep-sorted start
        "call_create_rc": "release_create_rc.yaml",
        "call_process_backports_after_add": "release_process_backports.yaml",
        "call_process_backports_only": "release_process_backports.yaml",
        "call_promote": "release_promote.yaml",
        "call_sync_changelog": "release_sync_changelog.yaml",
        # keep-sorted end
    }
    for job_name, expected_wf in branch_dispatched_jobs.items():
        job = on_comment["jobs"][job_name]
        assert "uses" not in job, f"{job_name} should use workflow_dispatch, not uses"
        assert job.get("permissions") == {"actions": "write"}
        steps = job["steps"]
        assert len(steps) == 1
        assert steps[0]["name"].startswith("Dispatch: Release: ")
        assert f"gh workflow run {expected_wf}" in steps[0]["run"]
        assert '--repo "$REPO"' in steps[0]["run"]
        assert '--ref "$BRANCH"' in steps[0]["run"]
        assert '--raw-field "issue=$ISSUE"' in steps[0]["run"]
        assert steps[0]["env"]["REPO"] == "${{ github.repository }}"
        assert (
            steps[0]["env"]["BRANCH"]
            == "${{ needs.parse_comment.outputs.release_branch }}"
        )


def test_bcr_author_forwarded_across_release_workflows():
    """Validates that the triggering actor's name and email reach publish.yml."""
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"

    on_comment = yaml.safe_load(
        (workflows_dir / "on_comment.yaml").read_text(encoding="utf-8")
    )
    for job_name in ("call_create_rc", "call_promote"):
        step = on_comment["jobs"][job_name]["steps"][0]
        assert step["env"]["AUTHOR_NAME"] == "${{ github.actor }}"
        assert (
            step["env"]["AUTHOR_EMAIL"]
            == "${{ github.actor_id }}+${{ github.actor }}@users.noreply.github.com"
        )
        assert '--raw-field "author_name=$AUTHOR_NAME"' in step["run"]
        assert '--raw-field "author_email=$AUTHOR_EMAIL"' in step["run"]

    for wf_name, call_job in (
        ("release_create_rc.yaml", "call_release"),
        ("release_promote.yaml", "publish"),
        ("release_publish.yaml", "publish_bcr"),
    ):
        wf = yaml.safe_load((workflows_dir / wf_name).read_text(encoding="utf-8"))
        triggers = wf.get("on") or wf.get(True, {})
        for trigger in ("workflow_dispatch", "workflow_call"):
            inputs = triggers[trigger]["inputs"]
            assert "author_name" in inputs, f"{wf_name} {trigger} missing author_name"
            assert "author_email" in inputs, f"{wf_name} {trigger} missing author_email"
        with_cfg = wf["jobs"][call_job]["with"]
        assert with_cfg["author_name"] == "${{ inputs.author_name }}"
        assert with_cfg["author_email"] == "${{ inputs.author_email }}"

    publish_wf = yaml.safe_load(
        (workflows_dir / "publish.yml").read_text(encoding="utf-8")
    )
    publish_triggers = publish_wf.get("on") or publish_wf.get(True, {})
    for trigger in ("workflow_dispatch", "workflow_call"):
        inputs = publish_triggers[trigger]["inputs"]
        assert "author_name" in inputs
        assert "author_email" in inputs
    for job_name, job in publish_wf["jobs"].items():
        with_cfg = job["with"]
        assert with_cfg["author_name"] == "${{ inputs.author_name || github.actor }}", (
            f"publish.yml {job_name} missing author_name fallback"
        )
        assert (
            with_cfg["author_email"]
            == "${{ inputs.author_email || format('{0}+{1}@users.noreply.github.com', github.actor_id, github.actor) }}"
        ), f"publish.yml {job_name} missing author_email fallback"


def _is_pr_check_trigger(triggers: object) -> bool:
    """Checks whether a workflow `on:` block defines a presubmit PR check.

    Args:
        triggers: Parsed `on:` value from a workflow YAML file.

    Returns:
        True if the workflow triggers on `pull_request` events other than solely
        `closed`.
    """
    if triggers == "pull_request":
        return True
    if isinstance(triggers, list):
        return "pull_request" in triggers
    if isinstance(triggers, dict) and "pull_request" in triggers:
        pr_cfg = triggers["pull_request"]
        if not isinstance(pr_cfg, dict):
            return True
        return pr_cfg.get("types") != ["closed"]
    return False


def _assert_no_cancel_in_progress(concurrency: object, scope: str) -> None:
    """Asserts that a workflow or job concurrency block disables cancellation.

    Args:
        concurrency: Parsed `concurrency` value from a workflow or job mapping.
        scope: Human-readable workflow or job identifier for assertion messages.
    """
    if isinstance(concurrency, dict):
        assert not concurrency.get("cancel-in-progress"), (
            f"{scope} must not set cancel-in-progress"
        )


def test_pr_check_workflows_cancel_superseded_runs():
    """Validates concurrency settings on presubmit check vs mutating workflows."""
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"
    workflow_files = sorted(
        [*workflows_dir.glob("*.yaml"), *workflows_dir.glob("*.yml")]
    )
    assert workflow_files

    expected_concurrency = {
        "group": "${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}",
        "cancel-in-progress": True,
    }
    expected_pr_check_workflows = {
        # keep-sorted start
        "ci.yaml",
        "pr-metadata-checks.yaml",
        "pypi_bench.yaml",
        # keep-sorted end
    }

    actual_pr_check_workflows = set()
    for wf_file in workflow_files:
        wf = yaml.safe_load(wf_file.read_text(encoding="utf-8"))
        triggers = wf.get("on") or wf.get(True, {})
        concurrency = wf.get("concurrency")
        if _is_pr_check_trigger(triggers):
            actual_pr_check_workflows.add(wf_file.name)
            assert concurrency == expected_concurrency, (
                f"{wf_file.name} must cancel superseded PR runs via concurrency"
            )
        else:
            _assert_no_cancel_in_progress(concurrency, wf_file.name)
            for job_name, job in wf.get("jobs", {}).items():
                _assert_no_cancel_in_progress(
                    job.get("concurrency"), f"{wf_file.name} job '{job_name}'"
                )

    assert actual_pr_check_workflows == expected_pr_check_workflows


def test_on_pr_closed_dispatches_release_workflows():
    """Validates on_pr_closed.yaml uses pull_request_target safely with dispatch."""
    rf = bazel_runfiles.CreateOrRaise()
    workflows_dir = rf.root() / "rules_python/.github/workflows"

    on_pr_closed = yaml.safe_load(
        (workflows_dir / "on_pr_closed.yaml").read_text(encoding="utf-8")
    )
    triggers = on_pr_closed.get("on") or on_pr_closed.get(True, {})
    assert triggers == {
        "pull_request_target": {
            "types": ["closed"],
            "branches": ["main"],
        }
    }
    assert on_pr_closed.get("permissions") == {}

    parse_job = on_pr_closed["jobs"]["parse_pr"]
    assert parse_job.get("if") == "github.event.pull_request.merged == true"
    assert parse_job.get("permissions") == {
        "contents": "read",
        "issues": "read",
        "pull-requests": "read",
    }
    checkout_with = parse_job["steps"][0]["with"]
    assert checkout_with["persist-credentials"] is False
    # SECURITY: pull_request_target must never check out the PR head ref.
    assert "ref" not in checkout_with

    expected_pr_dispatches = {
        # keep-sorted start block=yes
        "dispatch_complete_prepare": (
            "release_complete_prepare.yaml",
            "complete-prepare",
        ),
        "dispatch_complete_sync_changelog": (
            "release_sync_changelog_complete.yaml",
            "complete-sync-changelog",
        ),
        "dispatch_process_backports": (
            "release_on_pr_merged.yaml",
            "process-backports",
        ),
        # keep-sorted end
    }
    for job_name, (wf_name, command) in expected_pr_dispatches.items():
        job = on_pr_closed["jobs"][job_name]
        assert job.get("permissions") == {"actions": "write"}
        assert job.get("if") == f"needs.parse_pr.outputs.command == '{command}'"
        steps = job["steps"]
        assert len(steps) == 1
        assert f"gh workflow run {wf_name}" in steps[0]["run"]
        assert '--repo "$REPO"' in steps[0]["run"]
        assert "--ref main" in steps[0]["run"]
        assert '--raw-field "pr=$PR_NUMBER"' in steps[0]["run"]
        assert steps[0]["env"]["REPO"] == "${{ github.repository }}"
        assert steps[0]["env"]["PR_NUMBER"] == "${{ needs.parse_pr.outputs.pr_number }}"

    on_pr_merged = yaml.safe_load(
        (workflows_dir / "release_on_pr_merged.yaml").read_text(encoding="utf-8")
    )
    on_pr_merged_triggers = on_pr_merged.get("on") or on_pr_merged.get(True, {})
    assert set(on_pr_merged_triggers.keys()) == {"workflow_dispatch", "workflow_call"}
    assert on_pr_merged.get("permissions") == {
        "contents": "write",
        "issues": "write",
        "pull-requests": "read",
    }

    # No workflow should trigger on pull_request closed, because fork PRs
    # receive read-only GITHUB_TOKEN even when merged.
    for wf_file in sorted(
        [*workflows_dir.glob("*.yaml"), *workflows_dir.glob("*.yml")]
    ):
        wf = yaml.safe_load(wf_file.read_text(encoding="utf-8"))
        wf_triggers = wf.get("on") or wf.get(True, {})
        if isinstance(wf_triggers, dict) and isinstance(
            wf_triggers.get("pull_request"), dict
        ):
            types = wf_triggers["pull_request"].get("types") or []
            assert "closed" not in types, (
                f"{wf_file.name} must not trigger on pull_request closed "
                "(fork PRs get a read-only token); dispatch from on_pr_closed.yaml"
            )
