"""Unit tests for scan_cleanup_candidates."""

from __future__ import annotations

import os
import pathlib
import stat
import subprocess
import sys
from collections.abc import Callable, Iterator

import pytest
import scan_cleanup_candidates as scanner


def _make_tree_writable(root: pathlib.Path) -> None:
    """Clears read-only bits under `root` so Windows teardown can delete it.

    `git add` writes read-only loose objects under `.git/objects/`; on Bazel
    7.x Windows, leftover read-only files in `tmp_path`
    (`TEST_UNDECLARED_OUTPUTS_DIR`) cause `test-wrapper.exe` cleanup to fail.

    Args:
        root: Directory tree to mark writable.
    """
    for dirpath, _, filenames in os.walk(root):
        dir_path = pathlib.Path(dirpath)
        dir_path.chmod(dir_path.stat().st_mode | stat.S_IWRITE | stat.S_IREAD)
        for filename in filenames:
            file_path = dir_path / filename
            file_path.chmod(file_path.stat().st_mode | stat.S_IWRITE | stat.S_IREAD)


@pytest.fixture(name="init_git_repo")
def fixture_init_git_repo(
    tmp_path: pathlib.Path,
) -> Iterator[Callable[[dict[str, str]], pathlib.Path]]:
    """Provides a factory that initializes a Git repo under `tmp_path`.

    Clears read-only bits under `.git/` during teardown for Windows cleanup.

    Args:
        tmp_path: Pytest temporary directory serving as the repository root.

    Yields:
        Callable mapping repo-root-relative file paths to text content and
        returning the initialized repository root.
    """
    created_git_dirs: list[pathlib.Path] = []

    def _create(files: dict[str, str]) -> pathlib.Path:
        subprocess.run(["git", "init", "--quiet"], cwd=tmp_path, check=True)
        created_git_dirs.append(tmp_path / ".git")
        for rel_path, content in files.items():
            target = tmp_path / rel_path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
        subprocess.run(["git", "add", "--", "."], cwd=tmp_path, check=True)
        return tmp_path

    yield _create

    for git_dir in created_git_dirs:
        _make_tree_writable(git_dir)


def test_stale_pragmas_handles_multiline_and_parent_package_visibility(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            "tests/BUILD.bazel": (
                'load("//python:defs.bzl", "py_test")  '
                "# buildifier: disable=bzl-visibility\n"
                "# buildifier: disable=bzl-visibility\n"
                'load("//python/cc:py_extension.bzl", "py_extension")\n'
                'load("//python/private:foo.bzl", "foo")  '
                "# buildifier: disable=bzl-visibility\n"
                "load(\n"
                '    "//python/private:bar.bzl",\n'
                '    "bar",\n'
                ")  # buildifier: disable=bzl-visibility\n"
                'load("//tests/support:mocks.bzl", "mocks")\n'
                "load(\n"
                '    "//python:py_library.bzl",\n'
                '    "py_library",\n'
                ")  # buildifier: disable=bzl-visibility\n"
            ),
            "python/private/pypi/helper.bzl": (
                'load("//python/private:common.bzl", "common")  '
                "# buildifier: disable=bzl-visibility\n"
            ),
            "sphinxdocs/tests/foo_tests.bzl": (
                'load("//sphinxdocs/private:util.bzl", "util")  '
                "# buildifier: disable=bzl-visibility\n"
            ),
        }
    )

    findings = scanner.scan_repository(repo, ["stale-pragmas"])

    assert findings == [
        scanner.Finding(
            category="stale-pragmas",
            path="python/private/pypi/helper.bzl",
            line=1,
            detail=(
                "unnecessary bzl-visibility pragma on load //python/private:common.bzl"
            ),
        ),
        scanner.Finding(
            category="stale-pragmas",
            path="tests/BUILD.bazel",
            line=1,
            detail=("unnecessary bzl-visibility pragma on load //python:defs.bzl"),
        ),
        scanner.Finding(
            category="stale-pragmas",
            path="tests/BUILD.bazel",
            line=2,
            detail=(
                "unnecessary bzl-visibility pragma on load //python/cc:py_extension.bzl"
            ),
        ),
        scanner.Finding(
            category="stale-pragmas",
            path="tests/BUILD.bazel",
            line=13,
            detail=(
                "unnecessary bzl-visibility pragma on load //python:py_library.bzl"
            ),
        ),
    ]


def test_deprecated_callers_handles_submodules_and_boundaries(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            "python/BUILD.bazel": (
                "alias(\n"
                '    name = "defs_bzl",\n'
                '    actual = ":defs",\n'
                '    deprecation = "Use //python:defs instead",\n'
                ")\n"
                "alias(\n"
                '    name = "foo",\n'
                '    actual = ":bar",\n'
                '    deprecation = "Use :bar",\n'
                ")\n"
            ),
            "sphinxdocs/sphinxdocs/BUILD.bazel": (
                "alias(\n"
                '    name = "old_docs",\n'
                '    actual = ":docs",\n'
                '    deprecation = "Use :docs",\n'
                ")\n"
            ),
            "tests/BUILD.bazel": (
                'deps = ["//python:defs_bzl", "//python:foo_extra"]\n'
            ),
            "gazelle/manifest/BUILD.bazel": (
                'deps = ["@rules_python//python:defs_bzl"]\n'
            ),
            "sphinxdocs/tests/BUILD.bazel": ('deps = ["//sphinxdocs:old_docs"]\n'),
            "docs/migration.md": "Migrate off `//python:defs_bzl`.\n",
            "CHANGELOG.md": "* `//python:defs_bzl` was added.\n",
        }
    )

    findings = scanner.scan_repository(repo, ["deprecated-callers"])

    assert findings == [
        scanner.Finding(
            category="deprecated-callers",
            path="python/BUILD.bazel",
            line=2,
            detail=(
                "//python:defs_bzl (Use //python:defs instead) "
                "referenced by: gazelle/manifest/BUILD.bazel, tests/BUILD.bazel"
            ),
        ),
        scanner.Finding(
            category="deprecated-callers",
            path="sphinxdocs/sphinxdocs/BUILD.bazel",
            line=2,
            detail=(
                "//sphinxdocs/sphinxdocs:old_docs (Use :docs) "
                "referenced by: sphinxdocs/tests/BUILD.bazel"
            ),
        ),
    ]


def test_unused_targets_detects_same_package_and_bare_references(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            "python/private/BUILD.bazel": (
                "filegroup(\n"
                '    name = "distribution",\n'
                '    srcs = ["a.bzl"],\n'
                ")\n"
                "filegroup(\n"
                '    name = "cross_pkg_used",\n'
                '    srcs = ["b.bzl"],\n'
                ")\n"
                "py_binary(\n"
                '    name = "bzl_default_used",\n'
                '    srcs = ["tool.py"],\n'
                ")\n"
                "filegroup(\n"
                '    name = "bare_ref_used",\n'
                '    srcs = ["shell.sh"],\n'
                ")\n"
                "filegroup(\n"
                '    name = "consumer",\n'
                '    srcs = ["bare_ref_used"],\n'
                ")\n"
                "filegroup(\n"
                '    name = "dead_group",\n'
                '    srcs = ["c.bzl"],\n'
                ")\n"
            ),
            "python/private/rule.bzl": 'TOOL = Label(":bzl_default_used")\n',
            "tests/BUILD.bazel": (
                'deps = ["//python/private:cross_pkg_used", '
                '"//python/private:consumer", '
                '"//python/private:dead_group_extra"]\n'
            ),
        }
    )

    findings = scanner.scan_repository(repo, ["unused-targets"])

    assert findings == [
        scanner.Finding(
            category="unused-targets",
            path="python/private/BUILD.bazel",
            line=21,
            detail="unreferenced filegroup //python/private:dead_group",
        ),
    ]


def test_dead_starlark_symbols_strips_docstrings(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            "python/private/helpers.bzl": (
                '"""Docs mentioning _dead_fn and DEAD_CONST."""\n'
                "\n"
                "DEAD_CONST = 1\n"
                "USED_CONST = 2\n"
                "\n"
                "def _dead_fn():\n"
                "    return USED_CONST\n"
            ),
        }
    )

    findings = scanner.scan_repository(repo, ["dead-starlark-symbols"])

    assert findings == [
        scanner.Finding(
            category="dead-starlark-symbols",
            path="python/private/helpers.bzl",
            line=3,
            detail="unused Starlark const `DEAD_CONST`",
        ),
        scanner.Finding(
            category="dead-starlark-symbols",
            path="python/private/helpers.bzl",
            line=6,
            detail="unused Starlark def `_dead_fn`",
        ),
    ]


def test_dead_python_constants_detects_single_occurrence(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            "dev/tool.py": (
                "__all__ = ['USED']\n"
                "USED = 1\n"
                "UNUSED_FLAG: str = 'x'\n"
                "def run():\n"
                "    return USED\n"
            ),
            "dev/tool_test.py": "TEST_ONLY_CONST = 99\n",
        }
    )

    findings = scanner.scan_repository(repo, ["dead-python-constants"])

    assert findings == [
        scanner.Finding(
            category="dead-python-constants",
            path="dev/tool.py",
            line=3,
            detail="single-occurrence Python constant `UNUSED_FLAG`",
        ),
    ]


def test_dead_python_constants_propagates_syntax_error(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo({"dev/broken.py": "def broken(:\n"})

    with pytest.raises(SyntaxError) as exc_info:
        scanner.scan_repository(repo, ["dead-python-constants"])

    assert exc_info.value.filename == "dev/broken.py"


def test_stale_bazel_comments_uses_minimum_supported_version(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            ".bazelci/presubmit.yml": (
                ".minimum_supported_version: &minimum_supported_version\n  bazel: 7.x\n"
            ),
            "python/private/foo.bzl": (
                "# Workaround for Bazel 6 and Bazel 7.0\n# Supported on Bazel 8\n"
            ),
            "tests/run.sh": "bazel 2>/dev/null build //...\n",
            "CHANGELOG.md": "* Fixed Bazel 6 build\n",
            "docs/history.md": "Migrated from Bazel 5.\n",
        }
    )

    findings = scanner.scan_repository(repo, ["stale-bazel-comments"])

    assert findings == [
        scanner.Finding(
            category="stale-bazel-comments",
            path="python/private/foo.bzl",
            line=1,
            detail=(
                "mentions Bazel 6 (minimum supported: 7.x): "
                "# Workaround for Bazel 6 and Bazel 7.0"
            ),
        ),
    ]


def test_stale_bazel_comments_errors_when_presubmit_missing(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo({"python/private/foo.bzl": "# Bazel 6\n"})

    with pytest.raises(ValueError, match="presubmit.yml"):
        scanner.scan_repository(repo, ["stale-bazel-comments"])


def test_non_git_root_attaches_stderr_banner(
    tmp_path: pathlib.Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Stop git from walking up to an enclosing repository on the host.
    monkeypatch.setenv("GIT_CEILING_DIRECTORIES", str(tmp_path.parent))

    with pytest.raises(subprocess.CalledProcessError) as exc_info:
        scanner.scan_repository(tmp_path, ["stale-pragmas"])

    notes = "\n".join(exc_info.value.__notes__)
    assert "==================== STDERR BEGIN ====================" in notes
    assert "==================== STDERR END ====================" in notes


def test_outputs_grouped_report(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
    capsys: pytest.CaptureFixture[str],
) -> None:
    repo = init_git_repo(
        {
            "tests/BUILD.bazel": (
                'load("//python:defs.bzl", "py_test")  '
                "# buildifier: disable=bzl-visibility\n"
            ),
        }
    )

    exit_code = scanner.main(
        ["--root", str(repo), "--categories", "stale-pragmas,unused-targets"]
    )

    assert exit_code == 0
    assert capsys.readouterr().out == (
        "=== stale-pragmas (1) ===\n"
        "  tests/BUILD.bazel:1: "
        "unnecessary bzl-visibility pragma on load //python:defs.bzl\n"
        "=== unused-targets (0) ===\n"
        "  (none)\n"
    )


def test_skips_scanner_self_test_fixtures(
    init_git_repo: Callable[[dict[str, str]], pathlib.Path],
) -> None:
    repo = init_git_repo(
        {
            ".bazelci/presubmit.yml": (
                ".minimum_supported_version: &minimum_supported_version\n  bazel: 7.x\n"
            ),
            "python/BUILD.bazel": (
                "alias(\n"
                '    name = "defs_bzl",\n'
                '    actual = ":defs",\n'
                '    deprecation = "Use //python:defs instead",\n'
                ")\n"
            ),
            ".agents/skills/codebase-cleanup/scripts/scan_cleanup_candidates_test.py": (
                'SAMPLE = "//python:defs_bzl"\n# Workaround for Bazel 6\n'
            ),
        }
    )

    findings = scanner.scan_repository(
        repo, ["deprecated-callers", "stale-bazel-comments"]
    )

    assert findings == []


def test_rejects_unknown_category(tmp_path: pathlib.Path) -> None:
    with pytest.raises(ValueError, match="Unknown category"):
        scanner.main(["--root", str(tmp_path), "--categories", "bogus"])


def test_rejects_empty_categories(tmp_path: pathlib.Path) -> None:
    with pytest.raises(ValueError, match="At least one category"):
        scanner.main(["--root", str(tmp_path), "--categories", " , "])


if __name__ == "__main__":
    sys.exit(pytest.main([__file__]))
