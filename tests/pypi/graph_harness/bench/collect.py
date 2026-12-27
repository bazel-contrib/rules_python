"""Measure the hub of a uv.lock benchmark with a nested Bazel, see README.md.

`collect.py measure` copies the declared files of rules_python and the
dummy wheels of `bench_wheels` into a temporary workspace, with a root
module that creates the hub `@bench_<fixture>` from the uv.lock file,
measures it on a cold Bazel server with the steps of README.md and writes
the metrics as JSON. `collect.py merge` merges the JSON files of several
fixtures.

Usage:

    collect.py measure --fixture=NAME --uv-lock=FILE --bazelversion=FILE \
        --bazel=BAZELISK --files=FILE --wheels=DIR --out=FILE \
        --python-version=X.Y [--python-version=X.Y ...] \
        [--requirement-cycles=FILE]
    collect.py merge --out=FILE FILE...

Each line of the `--files` file is `<path>\t<path in rules_python>`: the
path of a file relative to the working directory and the path of its copy
relative to the copy of rules_python.
"""

import argparse
import collections
import contextlib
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

# The rules_python package of the extension of the benchmark hubs.
_HARNESS_PACKAGE = "tests/pypi/graph_harness"
_EXTENSION_LABEL = "@rules_python//{}:extension.bzl".format(_HARNESS_PACKAGE)
_EXTENSION_ID = "@@rules_python+//{}:extension.bzl%bench".format(_HARNESS_PACKAGE)
_PYTHON_VERSION_FLAG = "--@rules_python//python/config_settings:python_version="

# The package of the root module with the dummy wheels of the whl
# repositories, see extension.bzl.
_WHEELS_PACKAGE = "wheels"

_WHEELS_BUILD_BAZEL = 'exports_files(glob(["*.whl"]))\n'

# The packages of the copied files that are not in `//:distribution`. They get
# an empty BUILD.bazel, without the test targets of rules_python.
_EXTRA_PACKAGES = [
    # keep-sorted start
    "tests/pypi/graph_harness",
    # keep-sorted end
]

# The timeout of each nested Bazel command. It is generous, because a cold
# command may download Bazel and the registry files on a slow machine, but a
# hung fetch fails the action instead of blocking it.
_TIMEOUT_SECS = 30 * 60

# The startup flags of the nested Bazel server. It runs while the outer
# server runs, so its heap is limited.
_STARTUP_FLAGS = [
    # keep-sorted start
    "--host_jvm_args=-Djava.net.preferIPv4Stack=true",
    "--host_jvm_args=-Xmx1g",
    "--ignore_all_rc_files",
    # Stop the server if the collector dies before it shuts the server down.
    "--max_idle_secs=600",
    # keep-sorted end
]

_MODULE_BAZEL = """\
module(name = "bench")

bazel_dep(name = "rules_python", version = "0.0.0")
local_path_override(
    module_name = "rules_python",
    path = "rules_python",
)

python = use_extension("@rules_python//python/extensions:python.bzl", "python")
{toolchains}
bench = use_extension("{extension}", "bench")
{parses}use_repo(bench, "{hub}")
"""

_TOOLCHAIN = """\
python.toolchain(python_version = "{python_version}")
"""

_PARSE = """\
bench.parse(
    experimental_requirement_cycles = {cycles},
    hub_name = "{hub}",
    python_version = "{python_version}",
    target_platforms = [
        "linux_aarch64",
        "linux_x86_64",
        "osx_aarch64",
        "windows_x86_64",
    ],
    uv_lock = "//:uv.lock",
)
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

_STDERR_BEGIN = "=" * 20 + " STDERR BEGIN " + "=" * 20
_STDERR_END = "=" * 20 + " STDERR END " + "=" * 20


def module_bazel(fixture, requirement_cycles, python_versions):
    """Return the root MODULE.bazel of the nested workspace of a fixture.

    Args:
        fixture: str, the name of the fixture.
        requirement_cycles: dict[str, list[str]], the packages of each group
            of `experimental_requirement_cycles`.
        python_versions: list[str], the Python versions of the hub, e.g.
            `3.12`, with a `parse` call each.
    """
    hub = "bench_" + fixture
    # A JSON dict of lists of strings is also a Starlark literal.
    cycles = json.dumps(requirement_cycles, sort_keys=True)
    toolchains = []
    parses = []
    for python_version in python_versions:
        toolchains.append(_TOOLCHAIN.format(python_version=python_version))
        parses.append(
            _PARSE.format(cycles=cycles, hub=hub, python_version=python_version)
        )
    return _MODULE_BAZEL.format(
        extension=_EXTENSION_LABEL,
        hub=hub,
        parses="".join(parses),
        toolchains="".join(toolchains),
    )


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
        raise ValueError("No analysis summary in:\n" + _stderr_block(stderr))
    targets, packages, configured = match.groups()
    if targets:
        analysis_targets = int(targets)
    else:
        # `Analyzed target <label>` of a single target.
        analysis_targets = 1
    return {
        "analysis_targets": analysis_targets,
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


def extension_repos(stdout):
    """Return the repositories that `bazel mod show_extension` lists.

    They are the `  - <repo>` lines before the usages of the extension, e.g.
    `  - bench_dev (imported by <root>)`.
    """
    repos = []
    for line in stdout.splitlines():
        if line.startswith("## Usage"):
            break
        if line.startswith("  - "):
            repos.append(line.removeprefix("  - ").split(" ")[0])
    return repos


def canonical_prefix(hub_dir):
    """Return the prefix of the canonical names of the extension repos.

    It is the canonical name of the hub without the hub name, e.g.
    `rules_python++bench+` of `<output base>/external/rules_python++bench+hub`.
    """
    name = os.path.basename(hub_dir)
    return name[: name.rindex("+") + 1]


def whl_repos_query(prefix, repos, hub):
    """Return the query of the targets of the whl repositories.

    They are the repositories of the extension without the hub.
    """
    patterns = []
    for repo in repos:
        if repo != hub:
            patterns.append("@@{}{}//...".format(prefix, repo))
    return " + ".join(patterns)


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
    """Merge the metrics of several fixtures of the same Bazel into one."""
    merged = {"bazel": results[0]["bazel"], "fixtures": {}}
    for result in results:
        merged["fixtures"].update(result["fixtures"])
    return merged


def _stderr_block(stderr):
    """Return the tail of a captured stderr between the STDERR markers."""
    return "\n".join([_STDERR_BEGIN, stderr[-4000:], _STDERR_END])


def _home():
    # The action environment does not have HOME, see bench.bzl.
    return pwd.getpwuid(os.getuid()).pw_dir


def _user_cache_dir(platform, environ, home):
    """Return the cache directory of the user like Bazel does.

    It is `XDG_CACHE_HOME`, or `~/Library/Caches` on macOS and `~/.cache`
    elsewhere, see `GetCacheDir` of `blaze_util_<os>.cc`.
    """
    if environ.get("XDG_CACHE_HOME"):
        return environ["XDG_CACHE_HOME"]
    if platform == "darwin":
        return os.path.join(home, "Library", "Caches")
    return os.path.join(home, ".cache")


def bazelisk_home(platform=sys.platform, environ=os.environ, home=None):
    """Return the download cache of bazelisk to share with the user.

    It is `BAZELISK_HOME`, or `bazelisk` in the cache directory of Go's
    `os.UserCacheDir`, which ignores `XDG_CACHE_HOME` on macOS.
    """
    if environ.get("BAZELISK_HOME"):
        return environ["BAZELISK_HOME"]
    home = home or _home()
    if platform == "darwin":
        cache = os.path.join(home, "Library", "Caches")
    else:
        cache = _user_cache_dir(platform, environ, home)
    return os.path.join(cache, "bazelisk")


def repository_cache(platform=sys.platform, environ=os.environ, home=None, user=None):
    """Return the repository cache of Bazel to share with the nested Bazel.

    It is the repository cache of the default output user root.
    """
    root = os.path.join(
        _user_cache_dir(platform, environ, home or _home()),
        "bazel",
        "_bazel_" + (user or getpass.getuser()),
    )
    return os.path.join(root, "cache", "repos", "v1")


def _copy_files(files_list, dest):
    """Copy the files of a `--files` file into `dest`."""
    with open(files_list) as f:
        lines = f.read().splitlines()
    for line in lines:
        src, short_path = line.split("\t")
        out = os.path.join(dest, short_path)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        shutil.copyfile(src, out)


def copy_wheels(wheels, workspace):
    """Copy the dummy wheels into a package of the nested workspace."""
    dest = os.path.join(workspace, _WHEELS_PACKAGE)
    os.makedirs(dest)
    # Only the contents, because the outputs of Bazel are read-only.
    for filename in sorted(os.listdir(wheels)):
        shutil.copyfile(os.path.join(wheels, filename), os.path.join(dest, filename))
    pathlib.Path(dest, "BUILD.bazel").write_text(_WHEELS_BUILD_BAZEL)


def _workspace(args, root):
    """Create the nested workspace of the fixture from the declared files."""
    workspace = os.path.join(root, "ws")
    rules_python = os.path.join(workspace, "rules_python")
    _copy_files(args.files, rules_python)
    for package in _EXTRA_PACKAGES:
        pathlib.Path(rules_python, package, "BUILD.bazel").write_text("")
    copy_wheels(args.wheels, workspace)
    shutil.copyfile(args.uv_lock, os.path.join(workspace, "uv.lock"))
    shutil.copyfile(args.bazelversion, os.path.join(workspace, ".bazelversion"))
    requirement_cycles = {}
    if args.requirement_cycles:
        with open(args.requirement_cycles, encoding="utf-8") as f:
            requirement_cycles = json.load(f)
    pathlib.Path(workspace, "MODULE.bazel").write_text(
        module_bazel(args.fixture, requirement_cycles, args.python_version)
    )
    pathlib.Path(workspace, "BUILD.bazel").write_text(_BUILD_BAZEL)
    pathlib.Path(workspace, "warmup.py").write_text("")
    return workspace


def _hub_dir(output_base, hub):
    external = os.path.join(output_base, "external")
    for name in sorted(os.listdir(external)):
        if name.endswith("+" + hub) and os.path.isdir(os.path.join(external, name)):
            return os.path.join(external, name)
    raise ValueError("No repository of {} in {}".format(hub, external))


def _heap_mb(bazel):
    return parse_heap_mb(bazel.info("used-heap-size-after-gc"))


def _measure_extension(bazel, hub):
    """Measure the module extension on a cold server.

    Returns:
        dict[str, int | float]: the metrics of the extension.
    """
    _, profile = bazel.profiled("query", "@{}//:BUILD.bazel".format(hub))
    return {
        "extension_ms": profile.durations_ms.get(
            "evaluate module extension: " + _EXTENSION_ID, 0.0
        ),
        "extension_peak_mb": profile.peak_mb,
        "repos_fetched_extension": len(profile.fetched),
        "heap_after_extension_mb": _heap_mb(bazel),
    }


def _measure_loading(bazel, hub):
    """Measure the loading of the hub packages.

    Returns:
        dict[str, int | float]: the metrics of the loading.
    """
    result, profile = bazel.profiled("query", "@{}//...".format(hub))
    hub_files, hub_bytes = tree_size(_hub_dir(bazel.info("output_base"), hub))
    return {
        "loading_ms": profile.durations_ms.get("queryEnv.evaluateQuery", 0.0),
        "repos_fetched_loading": len(profile.fetched),
        "hub_targets": len(result.stdout.splitlines()),
        "hub_files": hub_files,
        "hub_bytes": hub_bytes,
        "heap_after_loading_mb": _heap_mb(bazel),
    }


def _measure_analysis(bazel, hub, python_version):
    """Measure the analysis of the hub after the analysis of the toolchains.

    A build has a single Python version, so it analyzes the hub for that one.

    Returns:
        dict[str, int | float]: the metrics of the analysis.
    """
    flag = _PYTHON_VERSION_FLAG + python_version
    bazel.run("build", "--nobuild", flag, "//:warmup")
    result, profile = bazel.profiled(
        "build",
        "--nobuild",
        flag,
        "@{}//...".format(hub),
    )
    metrics = {
        "analysis_ms": profile.durations_ms.get("runAnalysisPhase", 0.0),
        "repos_fetched_analysis": len(profile.fetched),
        "configurations": count_configurations(bazel.run("config").stdout),
        "heap_after_analysis_mb": _heap_mb(bazel),
    }
    metrics.update(parse_analyzed(result.stderr))
    return metrics


def _measure_repos(bazel):
    """List the repositories that the extension creates.

    The extension is reproducible like `pip`, so the lockfile does not list
    them. It runs after the analysis, because `bazel mod` fetches and loads
    the repositories that the analysis measures.

    Returns:
        list[str]: the apparent names of the repositories.
    """
    result = bazel.run("mod", "show_extension", _EXTENSION_LABEL + "%bench")
    return extension_repos(result.stdout)


def _measure_whl_loading(bazel, whl_query):
    """Measure the loading of the packages of the whl repositories.

    Returns:
        dict[str, int]: the metrics of the loading.
    """
    result = bazel.run("query", "--query_file=" + bazel.write_query(whl_query))
    return {"whl_targets": len(result.stdout.splitlines())}


def _packages(bazel, *args):
    """Return the packages of a query that have targets."""
    result = bazel.run("query", "--output=package", "--consistent_labels", *args)
    return result.stdout.split()


def _steps(bazel, packages, *args):
    """Return the Starlark steps of each package of a query.

    It runs after the other steps, because the flag makes the packages fail
    to load. The query always fails for the same reason, so instead of the
    exit code it checks that each of the `packages` has steps.
    """
    result = bazel.run(
        "query",
        "--keep_going",
        "--max_computation_steps=1",
        *args,
        check=False,
    )
    steps = parse_steps(result.stderr)
    missing = sorted(set(packages) - set(steps))
    if missing:
        sys.exit(
            "No steps for the packages: {}\n{}".format(
                ", ".join(missing), _stderr_block(result.stderr)
            )
        )
    return steps


def _measure_steps(bazel, hub, whl_query):
    """Measure the Starlark steps of the hub and the whl repository BUILD files.

    Returns:
        dict[str, int]: the metrics of the steps.
    """
    hub_query = "@{}//...".format(hub)
    whl_query_file = "--query_file=" + bazel.write_query(whl_query)
    # List all packages first, because the flag of `_steps` reloads them.
    hub_packages = _packages(bazel, hub_query)
    whl_packages = _packages(bazel, whl_query_file)
    hub_steps = _steps(bazel, hub_packages, hub_query)
    whl_steps = _steps(bazel, whl_packages, whl_query_file)
    return {
        "hub_packages": len(hub_steps),
        "hub_build_steps": sum(hub_steps.values()),
        "hub_build_steps_max": max(hub_steps.values()),
        "whl_packages": len(whl_steps),
        "whl_build_steps": sum(whl_steps.values()),
        "whl_build_steps_max": max(whl_steps.values()),
    }


def _measure(bazel, fixture, python_version):
    """Measure the hub of a fixture with the steps of README.md.

    Returns:
        dict[str, int | float]: the metrics, the floats rounded to a decimal.
    """
    hub = "bench_" + fixture
    metrics = {}
    metrics.update(_measure_extension(bazel, hub))
    metrics.update(_measure_loading(bazel, hub))
    metrics.update(_measure_analysis(bazel, hub, python_version))
    repos = _measure_repos(bazel)
    prefix = canonical_prefix(_hub_dir(bazel.info("output_base"), hub))
    whl_query = whl_repos_query(prefix, repos, hub)
    metrics["extension_repos"] = len(repos)
    metrics.update(_measure_whl_loading(bazel, whl_query))
    metrics.update(_measure_steps(bazel, hub, whl_query))
    for key, value in metrics.items():
        if isinstance(value, float):
            metrics[key] = round(value, 1)
    return metrics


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
            root,
        )
        with bazel.running():
            metrics = _measure(bazel, args.fixture, args.python_version[0])
    finally:
        shutil.rmtree(root)

    result = {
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


Profile = collections.namedtuple("Profile", ["durations_ms", "peak_mb", "fetched"])


class _Bazel:
    """Run commands in the nested workspace on its own server."""

    def __init__(self, bazel, workspace, output_user_root, tmp):
        self.bazel = bazel
        self.workspace = workspace
        self.startup = _STARTUP_FLAGS + [
            "--output_user_root=" + output_user_root,
        ]
        self.common = [
            "--repository_cache=" + repository_cache(),
            "--lockfile_mode=update",
            "--curses=no",
            "--color=no",
        ]
        self.tmp = tmp
        home = os.path.join(tmp, "home")
        os.makedirs(home)
        self.env = dict(
            os.environ,
            BAZELISK_HOME=bazelisk_home(),
            # A new HOME and TMPDIR, so that the user's files, e.g.
            # `~/.bazeliskrc`, do not change the metrics.
            HOME=home,
            TMPDIR=tmp,
        )
        self.profiles = 0

    def _call(self, cmd, check):
        """Run a command with `_TIMEOUT_SECS` and exit when it fails."""
        try:
            result = subprocess.run(
                cmd,
                cwd=self.workspace,
                env=self.env,
                capture_output=True,
                text=True,
                timeout=_TIMEOUT_SECS,
            )
        except subprocess.TimeoutExpired as e:
            # The output is bytes even with `text=True`, or None if there
            # was none.
            stderr = (e.stderr or b"").decode(errors="replace")
            sys.exit(
                "{} timed out after {} s:\n{}".format(
                    " ".join(cmd), _TIMEOUT_SECS, _stderr_block(stderr)
                )
            )
        if check and result.returncode:
            sys.exit(
                "{} failed with exit code {}:\n{}".format(
                    " ".join(cmd), result.returncode, _stderr_block(result.stderr)
                )
            )
        return result

    def run(self, command, *args, check=True):
        cmd = [self.bazel] + self.startup + [command] + self.common + list(args)
        return self._call(cmd, check)

    def profiled(self, command, *args):
        """Run a command with a profile, return the result and the profile."""
        self.profiles += 1
        profile = os.path.join(self.tmp, "profile{}.json.gz".format(self.profiles))
        result = self.run(command, "--profile=" + profile, *args)
        return result, parse_profile(profile)

    def write_query(self, query):
        """Write a query into a file for `--query_file`, return its path."""
        path = os.path.join(self.tmp, "query.txt")
        with open(path, "w") as f:
            f.write(query)
        return path

    def info(self, key):
        return self.run("info", key).stdout.strip()

    @contextlib.contextmanager
    def running(self):
        """Shut the server down at the end, also after an error."""
        try:
            yield
        except BaseException:
            try:
                self.shutdown()
            except SystemExit as e:
                # Only a warning, so that it does not hide the first error.
                print("WARNING: {}".format(e), file=sys.stderr)
            raise
        self.shutdown()

    def shutdown(self):
        self._call([self.bazel] + self.startup + ["shutdown"], check=True)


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
    measure.add_argument(
        "--wheels",
        required=True,
        help="the directory of the dummy wheels of `bench_wheels`",
    )
    measure.add_argument(
        "--python-version",
        action="append",
        required=True,
        help="a Python version of the hub, the analysis uses the first one",
    )
    measure.add_argument(
        "--requirement-cycles",
        help="the JSON file of the `experimental_requirement_cycles` of the hub",
    )
    measure.add_argument("--out", required=True)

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
