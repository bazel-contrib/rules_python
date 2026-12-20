"""Measure the hub of a uv.lock benchmark with a nested Bazel, see README.md.

`collect.py measure` copies the declared files of rules_python into a
temporary workspace, with a root module that creates the hub
`@bench_<fixture>` from the uv.lock file, and runs on a cold Bazel server:

1. `bazel query @bench_<fixture>//:BUILD.bazel`: the module extension.
2. `bazel query @bench_<fixture>//...`: the loading of the hub packages.
3. `bazel build --nobuild //:warmup`: the analysis of the toolchains.
4. `bazel build --nobuild @bench_<fixture>//...`: the analysis of the hub.
5. `bazel query --max_computation_steps=1 @bench_<fixture>//...`: the
   Starlark steps of each hub BUILD file, from the errors.

The metrics are written as JSON. `collect.py merge` merges the JSON files of
several fixtures.
"""

import argparse
import collections
import getpass
import gzip
import json
import os
import pathlib
import pwd
import re
import shutil
import subprocess
import sys
import tempfile

# The version of the JSON format.
_VERSION = 1

# The rules_python package of the extension of the benchmark hubs.
_HARNESS_PACKAGE = "tests/pypi/graph_harness"
_EXTENSION_LABEL = "@rules_python//{}:extension.bzl".format(_HARNESS_PACKAGE)
_EXTENSION_ID = "@@rules_python+//{}:extension.bzl%bench".format(_HARNESS_PACKAGE)
_PYTHON_VERSION = "--@rules_python//python/config_settings:python_version=3.12"

_MODULE_BAZEL = """\
module(name = "bench")

bazel_dep(name = "rules_python", version = "0.0.0")
local_path_override(
    module_name = "rules_python",
    path = "rules_python",
)

python = use_extension("@rules_python//python/extensions:python.bzl", "python")
python.toolchain(python_version = "3.12")

bench = use_extension("{extension}", "bench")
bench.parse(
    hub_name = "{hub}",
    python_version = "3.12",
    target_platforms = [
        "linux_aarch64",
        "linux_x86_64",
        "osx_aarch64",
        "windows_x86_64",
    ],
    uv_lock = "//:uv.lock",
)
use_repo(bench, "{hub}")
"""

_BUILD_BAZEL = """\
load("@rules_python//python:py_library.bzl", "py_library")

# Analyzed before the hub, so that the analysis of the hub does not include
# the toolchains.
py_library(
    name = "warmup",
    srcs = ["warmup.py"],
)
"""

_ANALYZED_RE = re.compile(
    r"INFO: Analyzed (?:(\d+) targets|target \S+) "
    + r"\((\d+) packages loaded, (\d+) targets configured\)"
)
_STEPS_RE = re.compile(
    r"no such package '([^']*)': BUILD file computation took (\d+) steps"
)


def module_bazel(fixture):
    """Return the root MODULE.bazel of the nested workspace of a fixture."""
    return _MODULE_BAZEL.format(
        extension=_EXTENSION_LABEL,
        hub="bench_" + fixture,
    )


Profile = collections.namedtuple("Profile", ["durations_ms", "peak_mb", "fetched"])


def parse_profile(path):
    """Parse a `--profile` file.

    Returns:
        Profile: the longest duration in ms of each event name, the peak
        memory of Bazel in MB and the fetched repositories.
    """
    with gzip.open(path, "rt") as f:
        events = json.load(f)["traceEvents"]
    durations = {}
    peak = 0.0
    fetched = set()
    for e in events:
        name = e.get("name", "")
        if e.get("ph") == "X":
            durations[name] = max(durations.get(name, 0.0), e.get("dur", 0) / 1000.0)
            if e.get("cat") == "Fetching repository":
                fetched.add(name)
        elif e.get("ph") == "C" and name == "Memory usage (Bazel)":
            for value in e.get("args", {}).values():
                peak = max(peak, float(value))
    return Profile(durations, peak, fetched)


def parse_analyzed(stderr):
    """Parse the `INFO: Analyzed ...` summary of a build."""
    match = _ANALYZED_RE.search(stderr)
    if not match:
        raise ValueError("No analysis summary in:\n" + stderr[-2000:])
    targets, packages, configured = match.groups()
    return {
        "analysis_targets": int(targets) if targets else 1,
        "analysis_packages_loaded": int(packages),
        "analysis_targets_configured": int(configured),
    }


def parse_steps(stderr):
    """Return the Starlark steps of each package from the errors of a query."""
    steps = {}
    for match in _STEPS_RE.finditer(stderr):
        steps[match.group(1)] = int(match.group(2))
    return steps


def parse_heap_mb(stdout):
    """Parse `bazel info used-heap-size-after-gc`, e.g. `123MB`."""
    return float(stdout.strip().removesuffix("MB"))


def count_configurations(stdout):
    """Count the configurations that `bazel config` lists."""
    count = 0
    for line in stdout.splitlines()[1:]:
        if line.strip():
            count += 1
    return count


def count_extension_repos(lock):
    """Count the repositories of the bench extension in a MODULE.bazel.lock."""
    count = 0
    for extension_id, factors in lock.get("moduleExtensions", {}).items():
        if extension_id != _EXTENSION_ID:
            continue
        for value in factors.values():
            count += len(value.get("generatedRepoSpecs", {}))
    return count


def count_packages(stdout):
    """Count the packages of the targets that a query printed."""
    packages = set()
    for line in stdout.splitlines():
        if line.strip():
            packages.add(line.split(":")[0])
    return len(packages)


def tree_size(root):
    """Return the number of files and their bytes under a directory."""
    files = 0
    size = 0
    for dirpath, _, filenames in os.walk(root):
        for filename in filenames:
            files += 1
            size += os.path.getsize(os.path.join(dirpath, filename))
    return files, size


def merge(results):
    """Merge the metrics of several fixtures into one result."""
    merged = {"version": _VERSION, "bazel": None, "fixtures": {}}
    for result in results:
        if merged["bazel"] is None:
            merged["bazel"] = result.get("bazel")
        for fixture, metrics in result["fixtures"].items():
            if fixture in merged["fixtures"]:
                raise ValueError("Duplicate fixture: " + fixture)
            merged["fixtures"][fixture] = metrics
    return merged


def _home():
    # The action environment does not have HOME, see bench.bzl.
    return pwd.getpwuid(os.getuid()).pw_dir


def _bazelisk_home():
    """Return the download cache of bazelisk to share with the user.

    It is not an argument, so that it is not a part of the cache key.
    """
    if os.environ.get("BENCH_BAZELISK_HOME"):
        return os.environ["BENCH_BAZELISK_HOME"]
    if sys.platform == "darwin":
        return os.path.join(_home(), "Library", "Caches", "bazelisk")
    return os.path.join(_home(), ".cache", "bazelisk")


def _repository_cache():
    """Return the repository cache to share with the nested Bazel.

    It is not an argument, so that it is not a part of the cache key.
    """
    if os.environ.get("BENCH_REPOSITORY_CACHE"):
        return os.environ["BENCH_REPOSITORY_CACHE"]
    user = getpass.getuser()
    if sys.platform == "darwin":
        root = "/private/var/tmp/_bazel_" + user
    else:
        root = os.path.join(_home(), ".cache", "bazel", "_bazel_" + user)
    return os.path.join(root, "cache", "repos", "v1")


class _Bazel:
    """Run commands in the nested workspace on its own server."""

    def __init__(self, bazel, workspace, output_user_root, startup, tmp):
        self.bazel = bazel
        self.workspace = workspace
        self.startup = [
            "--ignore_all_rc_files",
            "--output_user_root=" + output_user_root,
            # Stop the server if the collector dies.
            "--max_idle_secs=600",
        ] + startup
        self.common = [
            "--repository_cache=" + _repository_cache(),
            "--lockfile_mode=update",
            "--curses=no",
            "--color=no",
        ]
        self.tmp = tmp
        home = os.path.join(tmp, "home")
        os.makedirs(home)
        self.env = dict(
            os.environ,
            BAZELISK_HOME=_bazelisk_home(),
            # A new HOME and TMPDIR, so that the user's files, e.g.
            # `~/.bazeliskrc`, do not change the metrics.
            HOME=home,
            TMPDIR=tmp,
        )
        self.profiles = 0

    def run(self, command, *args, check=True):
        cmd = [self.bazel] + self.startup + [command] + self.common + list(args)
        result = subprocess.run(
            cmd,
            cwd=self.workspace,
            env=self.env,
            capture_output=True,
            text=True,
        )
        if check and result.returncode:
            sys.exit("{} failed:\n{}".format(" ".join(cmd), result.stderr[-4000:]))
        return result

    def profiled(self, command, *args):
        """Run a command with a profile, return the result and the profile."""
        self.profiles += 1
        profile = os.path.join(self.tmp, "profile{}.json.gz".format(self.profiles))
        result = self.run(command, "--profile=" + profile, *args)
        return result, parse_profile(profile)

    def info(self, key):
        return self.run("info", key).stdout.strip()

    def shutdown(self):
        subprocess.run(
            [self.bazel] + self.startup + ["shutdown"],
            cwd=self.workspace,
            env=self.env,
            capture_output=True,
        )


def _copy_files(files_list, dest):
    with open(files_list) as f:
        for line in f:
            line = line.rstrip("\n")
            if not line:
                continue
            src, short_path = line.split("\t")
            out = os.path.join(dest, short_path)
            os.makedirs(os.path.dirname(out), exist_ok=True)
            shutil.copyfile(src, out)


def _workspace(args, root):
    """Create the nested workspace of the fixture from the declared files."""
    workspace = os.path.join(root, "ws")
    rules_python = os.path.join(workspace, "rules_python")
    _copy_files(args.files, rules_python)
    # The package of the extension, without the test targets of the harness.
    pathlib.Path(rules_python, _HARNESS_PACKAGE, "BUILD.bazel").write_text("")
    shutil.copyfile(args.uv_lock, os.path.join(workspace, "uv.lock"))
    shutil.copyfile(args.bazelversion, os.path.join(workspace, ".bazelversion"))
    pathlib.Path(workspace, "MODULE.bazel").write_text(module_bazel(args.fixture))
    pathlib.Path(workspace, "BUILD.bazel").write_text(_BUILD_BAZEL)
    pathlib.Path(workspace, "warmup.py").write_text("")
    return workspace


def _hub_dir(output_base, hub):
    external = os.path.join(output_base, "external")
    for name in sorted(os.listdir(external)):
        if name.endswith("+" + hub) and os.path.isdir(os.path.join(external, name)):
            return os.path.join(external, name)
    raise ValueError("No repository of {} in {}".format(hub, external))


def _measure(bazel, workspace, fixture):
    hub = "bench_" + fixture
    m = {}

    # 1. The module extension on a cold server.
    _, profile = bazel.profiled("query", "@{}//:BUILD.bazel".format(hub))
    m["extension_ms"] = profile.durations_ms.get(
        "evaluate module extension: " + _EXTENSION_ID, 0.0
    )
    m["extension_peak_mb"] = profile.peak_mb
    m["repos_fetched_extension"] = len(profile.fetched)
    with open(os.path.join(workspace, "MODULE.bazel.lock")) as f:
        m["extension_repos"] = count_extension_repos(json.load(f))
    m["heap_after_extension_mb"] = parse_heap_mb(bazel.info("used-heap-size-after-gc"))

    # 2. The loading of the hub packages.
    result, profile = bazel.profiled("query", "@{}//...".format(hub))
    m["loading_ms"] = profile.durations_ms.get("queryEnv.evaluateQuery", 0.0)
    m["repos_fetched_loading"] = len(profile.fetched)
    m["hub_targets"] = len(result.stdout.splitlines())
    packages_with_targets = count_packages(result.stdout)
    m["hub_files"], m["hub_bytes"] = tree_size(
        _hub_dir(bazel.info("output_base"), hub),
    )
    m["heap_after_loading_mb"] = parse_heap_mb(bazel.info("used-heap-size-after-gc"))

    # 3. and 4. The analysis of the hub after the toolchains.
    bazel.run("build", "--nobuild", _PYTHON_VERSION, "//:warmup")
    result, profile = bazel.profiled(
        "build",
        "--nobuild",
        _PYTHON_VERSION,
        "@{}//...".format(hub),
    )
    m["analysis_ms"] = profile.durations_ms.get("runAnalysisPhase", 0.0)
    m["repos_fetched_analysis"] = len(profile.fetched)
    m.update(parse_analyzed(result.stderr))
    m["configurations"] = count_configurations(bazel.run("config").stdout)
    m["heap_after_analysis_mb"] = parse_heap_mb(bazel.info("used-heap-size-after-gc"))

    # 5. The Starlark steps of the hub BUILD files, last, because the flag
    # makes the packages fail to load.
    result = bazel.run(
        "query",
        "--keep_going",
        "--max_computation_steps=1",
        "@{}//...".format(hub),
        check=False,
    )
    steps = parse_steps(result.stderr)
    # Some packages have no targets, so they are not in the query output.
    if len(steps) < packages_with_targets:
        sys.exit(
            "Expected the steps of at least {} packages, got {}:\n{}".format(
                packages_with_targets,
                len(steps),
                result.stderr[-4000:],
            ),
        )
    m["hub_packages"] = len(steps)
    m["hub_build_steps"] = sum(steps.values())
    m["hub_build_steps_max"] = max(steps.values())

    for key, value in m.items():
        if isinstance(value, float):
            m[key] = round(value, 1)
    return m


def _measure_main(args):
    with open(args.bazelversion) as f:
        bazel_version = f.read().strip()
    # Next to the output, because the temporary directory may be a small
    # tmpfs and the nested output base has the Bazel installation.
    out_dir = os.path.dirname(os.path.abspath(args.out))
    root = tempfile.mkdtemp(prefix="_bench_", dir=out_dir)
    try:
        workspace = _workspace(args, root)
        bazel = _Bazel(
            os.path.abspath(args.bazel),
            workspace,
            os.path.join(root, "u"),
            args.startup,
            root,
        )
        try:
            metrics = _measure(bazel, workspace, args.fixture)
        finally:
            bazel.shutdown()
    finally:
        shutil.rmtree(root, ignore_errors=True)

    result = {
        "version": _VERSION,
        "bazel": bazel_version,
        "fixtures": {args.fixture: metrics},
    }
    with open(args.out, "w") as f:
        json.dump(result, f, indent=2, sort_keys=True)
        f.write("\n")


def _merge_main(args):
    results = []
    for path in args.srcs:
        with open(path) as f:
            results.append(json.load(f))
    with open(args.out, "w") as f:
        json.dump(merge(results), f, indent=2, sort_keys=True)
        f.write("\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    measure = commands.add_parser("measure", help="measure a fixture")
    measure.add_argument("--fixture", required=True)
    measure.add_argument("--uv-lock", required=True)
    measure.add_argument("--bazelversion", required=True)
    measure.add_argument(
        "--bazel",
        required=True,
        help="the bazelisk binary, it runs the Bazel of `--bazelversion`",
    )
    measure.add_argument(
        "--files",
        required=True,
        help="lines of `<path>\\t<path in rules_python>` to copy",
    )
    measure.add_argument("--out", required=True)
    measure.add_argument(
        "--startup",
        action="append",
        default=[],
        help="a startup flag of the nested Bazel, repeatable",
    )

    merge_parser = commands.add_parser("merge", help="merge JSON files")
    merge_parser.add_argument("--out", required=True)
    merge_parser.add_argument("srcs", nargs="+")

    args = parser.parse_args(argv)
    if args.command == "measure":
        _measure_main(args)
    else:
        _merge_main(args)


if __name__ == "__main__":
    main()
