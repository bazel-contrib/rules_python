"""Write the dummy wheels of a uv.lock file for the hub benchmarks.

Each wheel of the uv.lock file gets a dummy wheel with the same filename, an
empty package and a METADATA with the `Requires-Dist` and `Provides-Extra`
of its package, see README.md. A package that `pip` would build, from an
sdist, a git or a URL source, or that has no wheels gets a
`<name>-<version>-py3-none-any.whl`, so that each version has its own dummy.
The wheels are zipped with Bazel's `zipper`, which writes the same bytes for
the same files. `direct_references.json` in the same directory has the dummy
wheel of each package of a git or a URL source, whose requirement line has no
version, see extension.bzl.

Usage:

    gen_wheels.py --uv-lock=FILE --zipper=ZIPPER --out=DIR
"""

import argparse
import json
import os
import re
import subprocess
import tempfile

import tomllib

_WHEEL = """\
Wheel-Version: 1.0
Generator: rules_python uv.lock hub benchmarks
Root-Is-Purelib: true
Tag: py3-none-any
"""

# The mode of the files in the wheels: `zipper` stores the mode of each file,
# so it must not depend on the umask.
_MODE = 0o644

# The file of the dummy wheels of the packages of a git or a URL source.
_DIRECT_REFERENCES = "direct_references.json"


def load_lock(text):
    """Decode a uv.lock file."""
    return tomllib.loads(text)


def _normalize(name):
    """Return the PEP 503 normalized name of a package."""
    return re.sub(r"[-_.]+", "-", name).lower()


def _escape(name):
    """Return the name of a package as in the filename of a wheel.

    It is the `name_` of `requirement` of pep508_requirement.bzl, which the
    extension uses for the filename of a dummy wheel.
    """
    return _normalize(name).replace("-", "_")


def _version(pkg):
    """Return the version of a package, `0` without one, e.g. `virtual`."""
    return pkg.get("version", "0")


def dummy_filename(pkg):
    """Return the filename of the dummy wheel of a package that pip builds."""
    return "{}-{}-py3-none-any.whl".format(_escape(pkg["name"]), _version(pkg))


def _wheel_filename(wheel):
    """Return the filename of a wheel of the uv.lock file.

    It is the basename of the `url`, else of the `path` of a wheel from a
    local index, else the `filename` of a wheel of a `path` source.
    """
    key = wheel.get("url") or wheel.get("path") or wheel["filename"]
    _, _, filename = key.rpartition("/")
    return filename


def lock_wheels(lock):
    """Return the package of each dummy wheel of a uv.lock file.

    Returns:
        dict[str, dict]: the package of each filename, the first package if
        two have the same filename.
    """
    wheels: dict[str, dict] = {}
    for pkg in lock.get("package", []):
        wheel_entries = pkg.get("wheels", [])
        for wheel in wheel_entries:
            wheels.setdefault(_wheel_filename(wheel), pkg)
        if "sdist" in pkg or not wheel_entries:
            wheels.setdefault(dummy_filename(pkg), pkg)
    return wheels


def _source_url(source):
    """Return the URL of the requirement line of a git or a URL source.

    It is the URL of `<name> @ <url>` without the fragment, like
    `_uv_lock_git_requirement` and `_uv_lock_url_requirement` of
    parse_requirements.bzl write it, or None for other sources.
    """
    if "git" in source:
        # `<repo url>?<query>#<commit>` becomes `git+<repo url>@<commit>`.
        head, _, commit = source["git"].partition("#")
        repo_url, _, _ = head.partition("?")
        return "git+{}@{}".format(repo_url, commit)
    if "url" in source:
        url, _, _ = source["url"].partition("#")
        return url
    return None


def direct_references(lock):
    """Return the dummy wheel of each package of a git or a URL source.

    Returns:
        dict[str, str]: the filename of each `<normalized name> @ <url>`.
    """
    refs = {}
    for pkg in lock.get("package", []):
        url = _source_url(pkg.get("source", {}))
        if url:
            key = "{} @ {}".format(_normalize(pkg["name"]), url)
            refs.setdefault(key, dummy_filename(pkg))
    return refs


def _requires_dist(dep, extra=None):
    """Return the `Requires-Dist` value of a dependency of the uv.lock file.

    Args:
        dep: the dependency, e.g. `{"name": "foo", "marker": "..."}`.
        extra: the extra of the package that needs it, or None.
    """
    value = dep["name"]
    if dep.get("extra"):
        value += "[{}]".format(",".join(dep["extra"]))
    marker = dep.get("marker", "")
    if extra:
        extra_marker = 'extra == "{}"'.format(extra)
        if marker:
            marker = "({}) and {}".format(marker, extra_marker)
        else:
            marker = extra_marker
    if marker:
        value += " ; " + marker
    return value


def metadata(pkg):
    """Return the METADATA of the dummy wheel of a package of the uv.lock."""
    lines = [
        "Metadata-Version: 2.1",
        "Name: " + pkg["name"],
        "Version: " + _version(pkg),
    ]
    for dep in pkg.get("dependencies", []):
        lines.append("Requires-Dist: " + _requires_dist(dep))
    for extra, deps in pkg.get("optional-dependencies", {}).items():
        lines.append("Provides-Extra: " + extra)
        for dep in deps:
            lines.append("Requires-Dist: " + _requires_dist(dep, extra))
    return "\n".join(lines) + "\n"


def wheel_files(pkg):
    """Return the files of the dummy wheel of a package in the zip order.

    Returns:
        dict[str, str]: the content of each path in the wheel.
    """
    escaped = _escape(pkg["name"])
    dist_info = "{}-{}.dist-info".format(escaped, _version(pkg))
    files = {
        dist_info + "/METADATA": metadata(pkg),
        dist_info + "/WHEEL": _WHEEL,
        escaped + "/__init__.py": "",
    }
    record = []
    for path in files:
        record.append(path + ",,")
    record.append(dist_info + "/RECORD,,")
    files[dist_info + "/RECORD"] = "\n".join(record) + "\n"
    return files


def _write_wheel(zipper, pkg, output, tmp):
    """Zip the dummy wheel of a package with `zipper`."""
    entries = []
    for i, (path, content) in enumerate(wheel_files(pkg).items()):
        if not content:
            # `<path>=` adds an empty file.
            entries.append(path + "=")
            continue
        src = os.path.join(tmp, str(i))
        # No newline translation, so that the wheels are the same on Windows.
        with open(src, "w", newline="\n") as f:
            f.write(content)
        os.chmod(src, _MODE)
        entries.append("{}={}".format(path, src))
    subprocess.run([zipper, "c", output] + entries, check=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--uv-lock", required=True)
    parser.add_argument("--zipper", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)

    with open(args.uv_lock) as f:
        lock = load_lock(f.read())
    os.makedirs(args.out, exist_ok=True)
    with open(os.path.join(args.out, _DIRECT_REFERENCES), "w") as f:
        json.dump(direct_references(lock), f, indent=2, sort_keys=True)
        f.write("\n")
    with tempfile.TemporaryDirectory() as tmp:
        for filename, pkg in lock_wheels(lock).items():
            _write_wheel(
                os.path.abspath(args.zipper),
                pkg,
                os.path.join(args.out, filename),
                tmp,
            )


if __name__ == "__main__":
    main()
