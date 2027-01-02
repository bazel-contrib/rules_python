#!/usr/bin/env python3
"""Read-only scanner for codebase cleanup candidates.

Scans Git-tracked files for high-signal cleanup leads:
- stale-pragmas: redundant `# buildifier: disable=bzl-visibility` pragmas
- deprecated-callers: internal references to in-repo deprecated BUILD targets
- unused-targets: unreferenced internal targets under private/tooling packages
- dead-starlark-symbols: single-occurrence Starlark defs/constants
- dead-python-constants: single-occurrence module-level Python constants
- stale-bazel-comments: comments referencing Bazel versions below the minimum
  supported version in `.bazelci/presubmit.yml`

All output paths are relative to the scanned repository root.

Usage:
    ./.agents/skills/codebase-cleanup/scripts/scan_cleanup_candidates.py
    ./.agents/skills/codebase-cleanup/scripts/scan_cleanup_candidates.py \\
        --categories stale-pragmas,deprecated-callers
"""

from __future__ import annotations

import argparse
import ast
import collections
import dataclasses
import pathlib
import re
import subprocess
import sys
from collections.abc import Callable, Mapping, Sequence

_BUILD_FILENAMES = frozenset(
    {
        # keep-sorted start
        "BUILD",
        "BUILD.bazel",
        # keep-sorted end
    }
)

_EXCLUDED_BAZEL_COMMENT_PREFIXES = (
    # keep-sorted start
    "docs/",
    "sphinxdocs/docs/",
    # keep-sorted end
)

# Timeout for local `git ls-files` subprocess calls.
_GIT_TIMEOUT_SECONDS = 30

_INTERNAL_TARGET_PREFIXES = (
    # keep-sorted start
    "dev/",
    "python/extensions/",
    "python/private/",
    "python/uv/private/",
    "sphinxdocs/sphinxdocs/private/",
    "tools/",
    # keep-sorted end
)

# Cap listed caller paths per deprecated target to keep output concise.
_MAX_CALLERS_IN_DETAIL = 5

# Max lines to walk backward from a closing `)` pragma to find `load(`.
_MAX_LOAD_BACKTRACK_LINES = 40

# Max lines to scan forward from a standalone pragma comment to find `load(`.
_MAX_PRAGMA_LOOKAHEAD_LINES = 4

_PRIVATE_SEGMENTS = frozenset({"internal", "private"})

_PYTHON_SCAN_PREFIXES = (
    # keep-sorted start
    ".github/workflows/",
    "dev/",
    "gazelle/",
    "python/",
    "sphinxdocs/",
    "tools/",
    # keep-sorted end
)

# Regular-file Git index modes; excludes symlinks (120000) and gitlinks (160000).
_REGULAR_GIT_MODES = frozenset({"100644", "100755"})

# Repo-root-relative POSIX paths of scanner self-test files whose synthetic
# fixtures mimic real cleanup leads.
_SELF_TEST_PATHS = frozenset(
    {
        # keep-sorted start
        ".agents/skills/codebase-cleanup/scripts/scan_cleanup_candidates_test.py",
        # keep-sorted end
    }
)

_SKIPPED_TARGET_NAMES = frozenset(
    {
        # keep-sorted start
        "all",
        "all_files",
        "bzl",
        "distribution",
        # keep-sorted end
    }
)

_STARLARK_SCAN_PREFIXES = (
    # keep-sorted start
    "gazelle/",
    "python/",
    "sphinxdocs/",
    "tools/",
    # keep-sorted end
)

# Bzlmod sub-modules mapped from repo-root-relative directory to module name.
_SUBMODULE_ROOTS = (
    # keep-sorted start
    ("gazelle", "rules_python_gazelle_plugin"),
    ("sphinxdocs", "sphinxdocs"),
    # keep-sorted end
)

_TEXT_FILENAMES = frozenset(
    {
        # keep-sorted start
        "BUILD",
        "WORKSPACE",
        "WORKSPACE.bzlmod",
        # keep-sorted end
    }
)

_TEXT_SUFFIXES = frozenset(
    {
        # keep-sorted start
        ".bat",
        ".bazel",
        ".bzl",
        ".c",
        ".cc",
        ".cfg",
        ".go",
        ".h",
        ".in",
        ".json",
        ".md",
        ".ps1",
        ".py",
        ".rs",
        ".sh",
        ".tmpl",
        ".toml",
        ".tpl",
        ".txt",
        ".yaml",
        ".yml",
        # keep-sorted end
    }
)

_BAZEL_VERSION_RE = re.compile(
    r"\bbazel\s+([1-9][0-9]*)(?:\.[0-9x]+)?\b(?!\s*>)",
    re.I,
)
_BUILD_RULE_RE = re.compile(
    r"^(alias|config_setting|filegroup|py_binary|py_library)\(\s*"
    r'name\s*=\s*"([^"]+)"',
    re.MULTILINE,
)
_DEPRECATED_TARGET_RE = re.compile(
    r'name\s*=\s*"([^"]+)"[^)]*deprecation\s*=\s*"([^"]+)"',
    re.DOTALL,
)
_LOAD_TARGET_RE = re.compile(r'"([^"]+\.bzl)"')
_MIN_BAZEL_VERSION_RE = re.compile(
    r"^\.minimum_supported_version:.*?^\s+bazel:\s*([1-9][0-9]*)\.",
    re.MULTILINE | re.DOTALL,
)
_PRAGMA_RE = re.compile(r"#\s*buildifier:\s*disable=[^\n]*\bbzl-visibility\b")
_STARLARK_CONST_RE = re.compile(r"^([A-Z_][A-Z0-9_]{2,})\s*=", re.MULTILINE)
_STARLARK_DEF_RE = re.compile(
    r"^def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(",
    re.MULTILINE,
)
_TOKEN_RE = re.compile(r"\b[A-Za-z_][A-Za-z0-9_]*\b")
_TRIPLE_QUOTE_RE = re.compile(r'"""[\s\S]*?"""')


def _parse_args(argv: Sequence[str] | None) -> argparse.Namespace:
    categories = tuple(_get_scanners())
    parser = argparse.ArgumentParser(
        description="Scan Git-tracked files for codebase cleanup leads.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=pathlib.Path("."),
        help="Repository root directory to scan.",
    )
    parser.add_argument(
        "--categories",
        default=",".join(categories),
        help=("Comma-separated categories to run. Choices: " + ", ".join(categories)),
    )
    return parser.parse_args(argv)


def _parse_categories(raw: str) -> list[str]:
    """Validates and normalizes the requested scanner categories.

    Args:
        raw: Comma-separated category names from `--categories`.

    Returns:
        Deduplicated list of valid category names in request order.
    """
    all_categories = tuple(_get_scanners())
    valid = set(all_categories)
    selected: list[str] = []
    seen: set[str] = set()
    for part in raw.split(","):
        category = part.strip()
        if not category:
            continue
        if category not in valid:
            raise ValueError(
                f"Unknown category {category!r}; expected one of: "
                + ", ".join(all_categories)
            )
        if category not in seen:
            seen.add(category)
            selected.append(category)
    if not selected:
        raise ValueError("At least one category must be specified.")
    return selected


def _decode_stream(stream: bytes | str | None) -> str:
    if stream is None:
        return ""
    if isinstance(stream, bytes):
        return stream.decode("utf-8", errors="replace")
    return stream


def _attach_process_output_notes(
    exc: subprocess.CalledProcessError | subprocess.TimeoutExpired,
) -> None:
    """Attaches demarcated STDOUT and STDERR notes to a subprocess exception.

    Args:
        exc: Failed or timed-out subprocess exception.
    """
    stdout = _decode_stream(exc.stdout)
    stderr = _decode_stream(exc.stderr)
    if stdout:
        exc.add_note(
            "==================== STDOUT BEGIN ====================\n"
            f"{stdout.rstrip()}\n"
            "==================== STDOUT END ===================="
        )
    if stderr:
        exc.add_note(
            "==================== STDERR BEGIN ====================\n"
            f"{stderr.rstrip()}\n"
            "==================== STDERR END ===================="
        )


def _run_git(repo_root: pathlib.Path, args: Sequence[str]) -> str:
    """Runs a read-only Git command and returns decoded stdout.

    Args:
        repo_root: Root directory of the Git repository.
        args: Arguments passed after `git`.

    Returns:
        Decoded stdout text using surrogateescape for arbitrary file paths.
    """
    try:
        proc = subprocess.run(
            ["git", *args],
            cwd=repo_root,
            capture_output=True,
            check=True,
            timeout=_GIT_TIMEOUT_SECONDS,
        )
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        _attach_process_output_notes(exc)
        raise
    return proc.stdout.decode("utf-8", errors="surrogateescape")


def _list_git_files(repo_root: pathlib.Path) -> list[str]:
    """Returns sorted repo-root-relative POSIX paths for live tracked files.

    Excludes symlinks, gitlinks/submodules, and unstaged working-tree
    deletions using Git index metadata.

    Args:
        repo_root: Root directory of the Git repository.

    Returns:
        Sorted list of repo-root-relative regular file paths.
    """
    # `-z` has no long option; it emits NUL-terminated, unquoted entries.
    deleted_raw = _run_git(repo_root, ["ls-files", "--deleted", "-z", "--"])
    deleted = {p for p in deleted_raw.split("\0") if p}

    staged_raw = _run_git(repo_root, ["ls-files", "--stage", "-z", "--"])
    paths: set[str] = set()
    for entry in staged_raw.split("\0"):
        if not entry:
            continue
        meta, _, rel_path = entry.partition("\t")
        mode = meta.split(" ", 1)[0]
        if mode in _REGULAR_GIT_MODES and rel_path not in deleted:
            paths.add(rel_path)
    return sorted(paths)


def _should_skip_file(rel_path: str) -> bool:
    """Returns True when a repo-root-relative path is outside text scanning.

    Args:
        rel_path: Repo-root-relative POSIX path.

    Returns:
        True if the file should not be loaded into the text corpus.
    """
    if rel_path in _SELF_TEST_PATHS:
        return True
    path = pathlib.PurePosixPath(rel_path)
    return path.name not in _TEXT_FILENAMES and path.suffix not in _TEXT_SUFFIXES


def _load_corpus(repo_root: pathlib.Path) -> _RepoCorpus:
    """Loads Git-tracked text files and builds token indexes.

    Args:
        repo_root: Root directory of the Git repository.

    Returns:
        Populated `_RepoCorpus` with repo-root-relative POSIX paths.
    """
    files: dict[str, str] = {}
    token_counts: collections.Counter[str] = collections.Counter()
    token_files: dict[str, set[str]] = collections.defaultdict(set)

    for rel_path in _list_git_files(repo_root):
        if _should_skip_file(rel_path):
            continue
        full_path = repo_root / rel_path
        text = full_path.read_text(encoding="utf-8", errors="ignore")
        files[rel_path] = text
        tokens = _TOKEN_RE.findall(text)
        token_counts.update(tokens)
        for token in set(tokens):
            token_files[token].add(rel_path)

    return _RepoCorpus(
        files=files,
        token_counts=token_counts,
        token_files=dict(token_files),
    )


def _is_build_file(rel_path: str) -> bool:
    return pathlib.PurePosixPath(rel_path).name in _BUILD_FILENAMES


def _package_of(rel_path: str) -> str:
    """Returns the repo-root-relative Bazel package path for a file.

    Args:
        rel_path: Repo-root-relative POSIX file path.

    Returns:
        Repo-root-relative package path (`""` for files at the repo root).
    """
    parent = str(pathlib.PurePosixPath(rel_path).parent)
    return "" if parent == "." else parent


def _extract_load_target(lines: Sequence[str], start_index: int) -> str | None:
    """Extracts the `.bzl` label associated with a `bzl-visibility` pragma.

    Handles inline pragmas on single-line or first-line `load(...)`, pragmas on
    the closing `)` line of a multi-line `load(...)`, and standalone comment
    lines immediately preceding a `load(...)`.

    Args:
        lines: 0-indexed file lines.
        start_index: Line index of the `# buildifier: disable=bzl-visibility`.

    Returns:
        The loaded `.bzl` label string if found, else `None`.
    """
    line = lines[start_index]
    same_line_match = _LOAD_TARGET_RE.search(line)
    if same_line_match:
        return same_line_match.group(1)

    code_before_comment = line.split("#", 1)[0].strip()
    if code_before_comment.endswith(")"):
        floor = max(0, start_index - _MAX_LOAD_BACKTRACK_LINES)
        for open_idx in range(start_index - 1, floor - 1, -1):
            if lines[open_idx].lstrip().startswith("load("):
                for scan_idx in range(open_idx, start_index + 1):
                    match = _LOAD_TARGET_RE.search(lines[scan_idx])
                    if match:
                        return match.group(1)
                return None
        return None

    if code_before_comment:
        return None

    ceiling = min(len(lines), start_index + _MAX_PRAGMA_LOOKAHEAD_LINES)
    for idx in range(start_index + 1, ceiling):
        candidate = lines[idx].strip()
        if not candidate or candidate.startswith("#"):
            continue
        next_match = _LOAD_TARGET_RE.search(candidate)
        if next_match:
            return next_match.group(1)
        if not candidate.startswith("load("):
            return None
    return None


def _requires_bzl_visibility_pragma(rel_path: str, target: str) -> bool:
    """Returns True when buildifier flags `target` loaded from `rel_path`.

    Buildifier permits loading `//<pkg>/private/...` and
    `//<pkg>/internal/...` anywhere inside the parent package tree `//<pkg>`.

    Args:
        rel_path: Repo-root-relative POSIX path of the loading file.
        target: Loaded `.bzl` label string (for example, `//python/private:x.bzl`).

    Returns:
        True if the load crosses a `private` or `internal` visibility boundary.
    """
    if target.startswith(":"):
        return False

    repo_prefix, sep, rest = target.partition("//")
    if not sep:
        return False
    target_pkg = rest.split(":", 1)[0]
    segments = [seg for seg in target_pkg.split("/") if seg]
    private_idx = -1
    for idx, seg in enumerate(segments):
        if seg in _PRIVATE_SEGMENTS:
            private_idx = idx
            break
    if private_idx < 0:
        return False

    if repo_prefix:
        return True

    parent_pkg = "/".join(segments[:private_idx])
    loader_pkg = _package_of(rel_path)
    for root_dir, _ in _SUBMODULE_ROOTS:
        prefix = root_dir + "/"
        if loader_pkg == root_dir:
            loader_pkg = ""
            break
        if loader_pkg.startswith(prefix):
            loader_pkg = loader_pkg.removeprefix(prefix)
            break
    if not parent_pkg:
        return False
    return not (loader_pkg == parent_pkg or loader_pkg.startswith(parent_pkg + "/"))


def _scan_stale_pragmas(corpus: _RepoCorpus) -> list[Finding]:
    """Finds unnecessary `buildifier: disable=bzl-visibility` pragmas.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings for pragmas on loads that do not cross a visibility boundary.
    """
    findings: list[Finding] = []
    for rel_path, text in corpus.files.items():
        if not (_is_build_file(rel_path) or rel_path.endswith(".bzl")):
            continue
        if "bzl-visibility" not in text:
            continue
        lines = text.splitlines()
        for idx, line in enumerate(lines):
            if not _PRAGMA_RE.search(line):
                continue
            target = _extract_load_target(lines, idx)
            if target is None:
                continue
            if _requires_bzl_visibility_pragma(rel_path, target):
                continue
            findings.append(
                Finding(
                    category="stale-pragmas",
                    path=rel_path,
                    line=idx + 1,
                    detail=f"unnecessary bzl-visibility pragma on load {target}",
                )
            )
    return findings


def _target_reference_patterns(
    pkg: str,
    target_name: str,
) -> tuple[re.Pattern[str], re.Pattern[str]]:
    """Builds boundary-anchored regexes matching references to a BUILD target.

    Args:
        pkg: Repo-root-relative Bazel package path of the defining BUILD file.
        target_name: Name of the target inside `pkg`.

    Returns:
        Pair of `(cross_pkg_re, same_pkg_re)` matching cross-package labels
        (including Bzlmod sub-module roots) and same-package `:target` labels.
    """
    pkg_variants: list[tuple[str, str]] = [("", pkg), ("@rules_python", pkg)]
    for root_dir, repo_name in _SUBMODULE_ROOTS:
        prefix = root_dir + "/"
        if pkg == root_dir:
            pkg_variants.append(("", ""))
            pkg_variants.append((f"@{repo_name}", ""))
        elif pkg.startswith(prefix):
            submodule_pkg = pkg.removeprefix(prefix)
            pkg_variants.append(("", submodule_pkg))
            pkg_variants.append((f"@{repo_name}", submodule_pkg))

    escaped_name = re.escape(target_name)
    alternatives: list[str] = []
    seen: set[str] = set()
    for repo_prefix, pkg_path in pkg_variants:
        full = f"{repo_prefix}//{pkg_path}:{target_name}"
        if full not in seen:
            seen.add(full)
            alternatives.append(re.escape(full))
        pkg_leaf = pathlib.PurePosixPath(pkg_path).name if pkg_path else ""
        if pkg_path and target_name == pkg_leaf:
            short = f"{repo_prefix}//{pkg_path}"
            if short not in seen:
                seen.add(short)
                alternatives.append(re.escape(short))

    cross_pkg_re = re.compile(
        r"(?<![A-Za-z0-9_./@-])(?:" + "|".join(alternatives) + r")(?![A-Za-z0-9_./:-])"
    )
    same_pkg_re = re.compile(
        rf"(?<![A-Za-z0-9_./-]):{escaped_name}(?![A-Za-z0-9_./:-])"
    )
    return cross_pkg_re, same_pkg_re


def _scan_deprecated_callers(corpus: _RepoCorpus) -> list[Finding]:
    """Finds internal callers of BUILD targets marked with `deprecation =`.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings listing each deprecated target and its internal callers.
    """
    findings: list[Finding] = []
    for rel_path, text in corpus.files.items():
        if not _is_build_file(rel_path) or "deprecation =" not in text:
            continue
        pkg = _package_of(rel_path)
        for match in _DEPRECATED_TARGET_RE.finditer(text):
            target_name = match.group(1)
            message = match.group(2)
            full_label = f"//{pkg}:{target_name}"
            cross_pkg_re, same_pkg_re = _target_reference_patterns(pkg, target_name)
            callers: list[str] = []
            for other_path, other_text in corpus.files.items():
                if other_path == rel_path or other_path.endswith(".md"):
                    continue
                if cross_pkg_re.search(other_text):
                    callers.append(other_path)
                elif _package_of(other_path) == pkg and same_pkg_re.search(other_text):
                    callers.append(other_path)
            if not callers:
                continue
            line_no = text[: match.start()].count("\n") + 1
            sorted_callers = sorted(callers)
            sample = ", ".join(sorted_callers[:_MAX_CALLERS_IN_DETAIL])
            extra = len(sorted_callers) - _MAX_CALLERS_IN_DETAIL
            suffix = f" (+{extra} more)" if extra > 0 else ""
            findings.append(
                Finding(
                    category="deprecated-callers",
                    path=rel_path,
                    line=line_no,
                    detail=(
                        f"{full_label} ({message}) referenced by: {sample}{suffix}"
                    ),
                )
            )
    return findings


def _has_target_reference(
    corpus: _RepoCorpus,
    build_path: str,
    pkg: str,
    target_name: str,
) -> bool:
    """Checks whether an internal BUILD target is referenced anywhere in repo.

    Matches cross-package labels (including Bzlmod sub-module roots),
    same-package `:target` labels in the BUILD file or sibling files, and bare
    quoted same-package target names in the defining BUILD file.

    Args:
        corpus: Preloaded repository text corpus.
        build_path: Repo-root-relative path to the defining BUILD file.
        pkg: Repo-root-relative package path of the defining BUILD file.
        target_name: Name of the target being checked.

    Returns:
        True if any reference is found in the defining file or another file.
    """
    cross_pkg_re, same_pkg_re = _target_reference_patterns(pkg, target_name)
    build_text = corpus.files[build_path]
    if same_pkg_re.search(build_text):
        return True
    bare_quoted = f'"{target_name}"'
    if build_text.count(bare_quoted) > 1:
        return True

    for other_path, other_text in corpus.files.items():
        if other_path == build_path:
            continue
        if cross_pkg_re.search(other_text):
            return True
        if _package_of(other_path) == pkg and same_pkg_re.search(other_text):
            return True
    return False


def _scan_unused_targets(corpus: _RepoCorpus) -> list[Finding]:
    """Finds unreferenced internal targets under private and tooling packages.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings for internal targets with no in-repo references.
    """
    findings: list[Finding] = []
    for rel_path, text in corpus.files.items():
        if not _is_build_file(rel_path):
            continue
        if not rel_path.startswith(_INTERNAL_TARGET_PREFIXES):
            continue
        pkg = _package_of(rel_path)
        for match in _BUILD_RULE_RE.finditer(text):
            kind = match.group(1)
            target_name = match.group(2)
            if target_name in _SKIPPED_TARGET_NAMES:
                continue
            if _has_target_reference(corpus, rel_path, pkg, target_name):
                continue
            line_no = text[: match.start()].count("\n") + 1
            findings.append(
                Finding(
                    category="unused-targets",
                    path=rel_path,
                    line=line_no,
                    detail=f"unreferenced {kind} //{pkg}:{target_name}",
                )
            )
    return findings


def _strip_docstrings(text: str) -> str:
    return _TRIPLE_QUOTE_RE.sub(
        lambda m: "\n" * m.group(0).count("\n"),
        text,
    )


def _scan_dead_starlark_symbols(corpus: _RepoCorpus) -> list[Finding]:
    """Finds single-occurrence private Starlark defs and constants.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings for Starlark defs or constants that appear only once outside
        docstrings.
    """
    findings: list[Finding] = []
    for rel_path, raw_text in corpus.files.items():
        if not rel_path.endswith(".bzl"):
            continue
        if not rel_path.startswith(_STARLARK_SCAN_PREFIXES):
            continue
        if "/tests/" in rel_path:
            continue
        code = _strip_docstrings(raw_text)
        in_private = "/private/" in rel_path

        for kind, pattern in (
            ("def", _STARLARK_DEF_RE),
            ("const", _STARLARK_CONST_RE),
        ):
            for match in pattern.finditer(code):
                name = match.group(1)
                is_private_name = name.startswith("_")
                if not (is_private_name or in_private):
                    continue
                if not is_private_name and corpus.token_files.get(name) != {rel_path}:
                    continue
                occurrences = len(re.findall(rf"\b{re.escape(name)}\b", code))
                if occurrences != 1:
                    continue
                line_no = code[: match.start()].count("\n") + 1
                findings.append(
                    Finding(
                        category="dead-starlark-symbols",
                        path=rel_path,
                        line=line_no,
                        detail=f"unused Starlark {kind} `{name}`",
                    )
                )
    return findings


def _should_skip_python_file(rel_path: str) -> bool:
    """Returns True when a repo-root-relative path is outside Python scanning.

    Args:
        rel_path: Repo-root-relative POSIX path.

    Returns:
        True if the file is not a non-test Python source under scanned prefixes.
    """
    if not rel_path.endswith(".py"):
        return True
    if not rel_path.startswith(_PYTHON_SCAN_PREFIXES):
        return True
    if "/tests/" in rel_path:
        return True
    name = pathlib.PurePosixPath(rel_path).name
    return name.endswith("_test.py") or name.startswith("test_")


def _scan_dead_python_constants(corpus: _RepoCorpus) -> list[Finding]:
    """Finds module-level Python constants appearing only once across the repo.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings for single-occurrence module-level Python assignments.
    """
    findings: list[Finding] = []
    for rel_path, text in corpus.files.items():
        if _should_skip_python_file(rel_path):
            continue
        tree = ast.parse(text, filename=rel_path)
        for node in tree.body:
            targets: list[tuple[str, int]] = []
            if isinstance(node, ast.Assign):
                for target in node.targets:
                    if isinstance(target, ast.Name):
                        targets.append((target.id, node.lineno))
            elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                targets.append((node.target.id, node.lineno))
            for name, line_no in targets:
                if name.startswith("__") and name.endswith("__"):
                    continue
                if corpus.token_counts[name] != 1:
                    continue
                findings.append(
                    Finding(
                        category="dead-python-constants",
                        path=rel_path,
                        line=line_no,
                        detail=f"single-occurrence Python constant `{name}`",
                    )
                )
    return findings


def _minimum_supported_bazel_major(corpus: _RepoCorpus) -> int:
    """Parses the minimum supported Bazel major version from presubmit config.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Major Bazel version number from `.bazelci/presubmit.yml`.
    """
    presubmit = corpus.files.get(".bazelci/presubmit.yml")
    if presubmit is None:
        raise ValueError(
            "Missing .bazelci/presubmit.yml; cannot determine minimum "
            "supported Bazel version."
        )
    match = _MIN_BAZEL_VERSION_RE.search(presubmit)
    if match is None:
        raise ValueError(
            "Could not parse .minimum_supported_version bazel version from "
            ".bazelci/presubmit.yml."
        )
    return int(match.group(1))


def _scan_stale_bazel_comments(corpus: _RepoCorpus) -> list[Finding]:
    """Finds mentions of Bazel versions older than `.minimum_supported_version`.

    Args:
        corpus: Preloaded repository text corpus.

    Returns:
        Findings for lines mentioning unsupported older Bazel major versions.
    """
    min_major = _minimum_supported_bazel_major(corpus)

    findings: list[Finding] = []
    for rel_path, text in corpus.files.items():
        if rel_path.startswith(_EXCLUDED_BAZEL_COMMENT_PREFIXES):
            continue
        if rel_path.endswith(".md"):
            continue
        for idx, line in enumerate(text.splitlines()):
            for match in _BAZEL_VERSION_RE.finditer(line):
                mentioned = int(match.group(1))
                if mentioned < min_major:
                    findings.append(
                        Finding(
                            category="stale-bazel-comments",
                            path=rel_path,
                            line=idx + 1,
                            detail=(
                                f"mentions Bazel {mentioned} "
                                f"(minimum supported: {min_major}.x): "
                                f"{line.strip()}"
                            ),
                        )
                    )
                    break
    return findings


def _get_scanners() -> Mapping[str, Callable[[_RepoCorpus], list[Finding]]]:
    """Returns the registry mapping scanner category names to scan functions.

    Returns:
        Sorted mapping of category name to scanner callable.
    """
    return {
        # keep-sorted start
        "dead-python-constants": _scan_dead_python_constants,
        "dead-starlark-symbols": _scan_dead_starlark_symbols,
        "deprecated-callers": _scan_deprecated_callers,
        "stale-bazel-comments": _scan_stale_bazel_comments,
        "stale-pragmas": _scan_stale_pragmas,
        "unused-targets": _scan_unused_targets,
        # keep-sorted end
    }


def scan_repository(
    repo_root: pathlib.Path,
    categories: Sequence[str],
) -> list[Finding]:
    """Runs the selected cleanup scanners against a Git repository.

    Args:
        repo_root: Root directory of the Git repository to scan.
        categories: Validated category names to execute.

    Returns:
        Deterministically sorted list of `Finding` items.
    """
    corpus = _load_corpus(repo_root)
    scanners = _get_scanners()
    findings: list[Finding] = []
    for category in categories:
        findings.extend(scanners[category](corpus))
    findings.sort(key=lambda f: (f.category, f.path, f.line, f.detail))
    return findings


def format_report(
    findings: Sequence[Finding],
    categories: Sequence[str],
) -> str:
    """Formats scanner findings into a grouped plain-text summary.

    Args:
        findings: Sorted sequence of `Finding` objects.
        categories: Categories that were scanned.

    Returns:
        Human-readable multi-line report.
    """
    by_category: dict[str, list[Finding]] = {cat: [] for cat in categories}
    for finding in findings:
        by_category[finding.category].append(finding)

    lines: list[str] = []
    for category in categories:
        items = by_category[category]
        lines.append(f"=== {category} ({len(items)}) ===")
        if not items:
            lines.append("  (none)")
            continue
        for item in items:
            lines.append(f"  {item.path}:{item.line}: {item.detail}")
    return "\n".join(lines) + "\n"


@dataclasses.dataclass(frozen=True)
class Finding:
    """A single unverified cleanup lead returned by the scanner."""

    # Scanner category name (for example, `stale-pragmas`).
    category: str
    # Repository-root-relative POSIX path to the file containing the lead.
    path: str
    # 1-indexed line number within `path`.
    line: int
    # Concise description of the lead.
    detail: str


@dataclasses.dataclass(frozen=True)
class _RepoCorpus:
    """Preloaded text files and token indexes for a repository."""

    # Mapping of repo-root-relative POSIX path to UTF-8 text content.
    files: Mapping[str, str]
    # Total identifier occurrence counts across all loaded files.
    token_counts: collections.Counter[str]
    # Mapping of identifier token to repo-root-relative paths containing it.
    token_files: Mapping[str, set[str]]


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entry point for scanning a repository for cleanup leads.

    Args:
        argv: Optional CLI argument list; defaults to `sys.argv[1:]`.

    Returns:
        Process exit code (`0` on success).
    """
    args = _parse_args(argv)
    categories = _parse_categories(args.categories)
    findings = scan_repository(args.root, categories)
    sys.stdout.write(format_report(findings, categories))
    return 0


if __name__ == "__main__":
    sys.exit(main())
