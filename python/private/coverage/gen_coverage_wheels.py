"""Generate the `coverage_wheels.bzl` file from the `uv.lock` file.

The WORKSPACE macros cannot read the `uv.lock` file or evaluate its markers,
so this resolves the `coverage` version that the lock selects for each Python
version and writes it together with the wheels of that version as plain data.

The input is a `uv.lock` file with a root package that depends on `coverage`
with markers that only use the Python version.

Usage:
    gen_coverage_wheels.py --lock=uv.lock --python_versions=3.9,3.10 --out=out.bzl
"""

import argparse
import json
import os
import pathlib
import posixpath
import subprocess
import sys
import urllib.parse

import tomllib
from packaging.markers import Marker
from packaging.utils import canonicalize_name, parse_wheel_filename

from python.runfiles import runfiles

_PACKAGE = "coverage"

_HEADER = '''\
"""The `coverage` wheels that the WORKSPACE toolchains use.

@generated from the `uv.lock` file by
`bazel run //python/private/coverage:coverage_wheels.update`. DO NOT EDIT.
"""
'''


def _marker_env(python_version: str) -> dict[str, str]:
    """Return the environment to evaluate the markers of the lock with.

    The result is only keyed by the Python version, so the rest of the
    environment is fixed, which also means that the result does not depend on
    the host that this is run on.
    """
    return {
        "implementation_name": "cpython",
        "implementation_version": f"{python_version}.0",
        "os_name": "posix",
        "platform_machine": "x86_64",
        "platform_python_implementation": "CPython",
        "platform_release": "",
        "platform_system": "Linux",
        "platform_version": "",
        "python_full_version": f"{python_version}.0",
        "python_version": python_version,
        "sys_platform": "linux",
    }


def _is_package(entry: dict) -> bool:
    return canonicalize_name(entry["name"]) == _PACKAGE


def _is_root(package: dict) -> bool:
    # The packages of the project that is locked are not from an index.
    return "virtual" in package["source"] or "editable" in package["source"]


def _locked_versions(lock: dict, env: dict[str, str]) -> set[str]:
    """Return the versions that the root packages depend on in the given env."""
    available = [p["version"] for p in lock["package"] if _is_package(p)]
    versions = set()
    for package in lock["package"]:
        if not _is_root(package):
            continue

        for dep in package.get("dependencies", []):
            if not _is_package(dep):
                continue
            if "marker" in dep and not Marker(dep["marker"]).evaluate(env):
                continue

            # The version is only present if the lock has more than one
            # version of the package.
            if "version" in dep:
                versions.add(dep["version"])
            else:
                versions.update(available)

    return versions


def resolve(lock: dict, python_versions: list[str]) -> dict[str, str]:
    """Resolve the `coverage` version for each Python version.

    Args:
        lock: The parsed `uv.lock` file.
        python_versions: The `X.Y` Python versions to resolve for.

    Returns:
        The `coverage` version that the lock selects for each Python version.
    """
    # Only the `coverage` wheels are written, so its dependencies would be
    # missing from the coverage tool of the WORKSPACE toolchains.
    other = {
        package["name"]
        for package in lock["package"]
        if not _is_package(package) and not _is_root(package)
    }
    if other:
        raise ValueError(
            f"Expected only the {_PACKAGE} package in the lock, got: {sorted(other)}"
        )

    resolved = {}
    for python_version in python_versions:
        versions = _locked_versions(lock, _marker_env(python_version))
        if len(versions) != 1:
            raise ValueError(
                f"Expected a single {_PACKAGE} version for Python "
                f"{python_version}, got: {sorted(versions)}"
            )
        resolved[python_version] = versions.pop()

    return resolved


def _is_usable(filename: str, interpreters: set[str]) -> bool:
    """Return whether the wheel can be selected for any of the interpreters.

    The Windows wheels are not usable, because the coverage tool is not
    supported on Windows with WORKSPACE.
    """
    _, _, _, tags = parse_wheel_filename(filename)
    for tag in tags:
        if tag.interpreter in interpreters and not tag.platform.startswith("win"):
            return True

    return False


def wheels(lock: dict, resolved: dict[str, str]) -> dict[str, list[dict[str, str]]]:
    """Return the wheels that can be selected for the resolved versions.

    Args:
        lock: The parsed `uv.lock` file.
        resolved: The `coverage` version for each `X.Y` Python version.

    Returns:
        The `filename`, `sha256` and `url` of each wheel by `coverage` version,
        sorted by the filename. Only the wheels for the Python versions that
        the `coverage` version is resolved for are included.
    """
    interpreters = {}
    for python_version, version in resolved.items():
        cpython = "cp" + python_version.replace(".", "")
        interpreters.setdefault(version, {"py3"}).add(cpython)

    ret = {}
    for package in lock["package"]:
        version = package["version"]
        if not _is_package(package) or version not in interpreters:
            continue

        whls = []
        for whl in package.get("wheels", []):
            path = urllib.parse.urlsplit(whl["url"]).path
            filename = posixpath.basename(path)
            if not _is_usable(filename, interpreters[version]):
                continue

            algo, _, digest = whl["hash"].partition(":")
            if algo != "sha256":
                raise ValueError(f"Expected a sha256 hash, got: {whl['hash']}")

            whls.append({"filename": filename, "sha256": digest, "url": whl["url"]})

        if not whls:
            raise ValueError(f"Expected wheels for {_PACKAGE} {version}, got none")

        ret[version] = sorted(whls, key=lambda whl: whl["filename"])

    return ret


def render(
    resolved: dict[str, str],
    wheels_by_version: dict[str, list[dict[str, str]]],
) -> str:
    """Render the contents of the `.bzl` file.

    Args:
        resolved: The `coverage` version for each Python version.
        wheels_by_version: The wheels of each `coverage` version.

    Returns:
        The contents, formatted in the same way as `buildifier` does it.
    """
    lines = [
        _HEADER,
        "# The `coverage` version that is locked for each `X.Y` Python version.",
        "COVERAGE_VERSIONS = {",
    ]
    # NOTE: `buildifier` sorts the dict items as strings, i.e. `3.10` is before
    # `3.9`, so the same order is used here to keep the file formatted.
    for python_version, version in sorted(resolved.items()):
        lines.append(f"    {json.dumps(python_version)}: {json.dumps(version)},")
    lines += [
        "}",
        "",
        "# The wheels of each `coverage` version.",
        "COVERAGE_WHEELS = {",
    ]
    for version, whls in sorted(wheels_by_version.items()):
        lines.append(f"    {json.dumps(version)}: [")
        for whl in whls:
            lines.append(f"        {json.dumps(whl, sort_keys=True)},")
        lines.append("    ],")
    lines += ["}", ""]
    return "\n".join(lines)


def main(argv: list[str]) -> None:
    # Do not accept the prefixes of the flags, so that the typos are errors.
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--lock", required=True, help="The uv.lock file to read.")
    parser.add_argument("--out", required=True, help="The .bzl file to write.")
    parser.add_argument(
        "--python_versions",
        required=True,
        help="Comma separated X.Y Python versions to resolve the wheels for.",
    )
    parser.add_argument(
        "--lock_runner",
        help=(
            "The runfiles path of the target that updates the uv.lock file in "
            "the source tree. If set, it is run first and --lock and --out "
            "are relative to the root of the source tree."
        ),
    )
    args = parser.parse_args(argv)

    root = pathlib.Path()
    if args.lock_runner:
        runner = runfiles.CreateOrRaise().Rlocation(args.lock_runner)
        assert runner is not None  # type assert
        subprocess.run([runner], check=True)
        root = pathlib.Path(os.environ["BUILD_WORKSPACE_DIRECTORY"])

    with (root / args.lock).open("rb") as f:
        lock = tomllib.load(f)

    resolved = resolve(lock, args.python_versions.split(","))
    content = render(resolved, wheels(lock, resolved))

    # Always use LF, so that the file is the same on all platforms.
    (root / args.out).write_text(content, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main(sys.argv[1:])
