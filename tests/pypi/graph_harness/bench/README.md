# uv.lock hub graph benchmarks

A dev tool to measure the cost of the hubs of `pip.parse(uv_lock = ...)`:
how many repositories, packages, targets and Starlark steps they need, and
how long they take to create, load and analyze, e.g. to compare two
branches. The metrics are the output of a Bazel action, so a remote cache
keeps them like any other build output. The targets are `manual`, so
`//...` does not build them.

## Fixtures

Each fixture is a hub `@bench_<fixture>`, created like the `pip` hubs by
`../extension.bzl`, for Python 3.12 and four platforms, except for the Python
versions of `examples_bzlmod_multi_python`. The extension uses
the same code as `pip`, including the `whl_library` of each wheel, but
`whl_library` extracts a dummy wheel instead of downloading the wheel.

The outer Bazel builds the dummy wheels, so no metric includes zipping them:
`:wheels_<fixture>` (`bench_wheels`, `gen_wheels.py`) writes a directory with a
dummy wheel of each wheel of the uv.lock file. Each has the filename of the
wheel, an empty package and a METADATA with the `Requires-Dist` and
`Provides-Extra` of its package, so the whl repositories depend on each other
like with `pip`. A wheel without a `url` is named after its `path`, else its
`filename`. A package that `pip` would build, from an sdist, a git or a URL
source, gets a `<name>-<version>-py3-none-any.whl`, so each version has its own
dummy. `direct_references.json` in the same directory has the dummy of each git
or URL source, whose requirement line has no version. The wheels are zipped with
`@bazel_tools//tools/zip:zipper`, which stores a fixed time, so the wheels have
the same bytes on each build and are cached like any other output. `collect.py`
copies them into the `wheels` package of the nested workspace, where each whl
repository gets its own `@@//wheels:<filename>`.

| Fixture | uv.lock |
|---------|---------|
| `dev` | `dev/uv.lock` |
| `examples_bzlmod` | `examples/bzlmod/uv.lock` |
| `examples_bzlmod_multi_python` | `examples/bzlmod/uv.lock` for Python 3.13, 3.14 and 3.15 |
| `sphinxdocs` | `sphinxdocs/dev/uv.lock` |
| `lerobot` | [`huggingface/lerobot@caf8e96`][lerobot] |
| `litellm` | [`BerriAI/litellm@0be643d`][litellm] |
| `pydantic_ai` | [`pydantic/pydantic-ai@9136fe9`][pydantic_ai] |
| `synth` | `gen_synth_lock.py 1000` |
| `synth_forks` | `gen_synth_lock.py 200 --forks-list-both` |

`examples_bzlmod_multi_python` has a `parse` call for each Python version of
the `pip` hub of `examples/bzlmod`. The whl repositories are created per
version, so only this fixture shows the cost of more versions: the
repositories that the extension creates and the targets, packages and Starlark
steps of the whl repositories. A build has a single Python version, so the
analysis is only measured for the first one, 3.13.

The `lerobot`, `litellm` and `pydantic_ai` locks are the uv.lock files of
these projects at a pinned commit. `python/private/internal_dev_deps.bzl`
downloads only the uv.lock file with `http_file` and its `sha256`, see
`pypi_bench_<fixture>_uv_lock`. To update one, change the commit in the URL
and the `sha256`.

[lerobot]: https://github.com/huggingface/lerobot/blob/caf8e96a1fdb765b0af1ea99a17818788ce79bfa/uv.lock
[litellm]: https://github.com/BerriAI/litellm/blob/0be643d575a22874e49ea7a9778135d7d5886d3c/uv.lock
[pydantic_ai]: https://github.com/pydantic/pydantic-ai/blob/9136fe90a8ba7cafcfe7146799583ab571101c99/uv.lock

The synthetic lock has extras on every third package, cycles between the
extras of a package and a package forked per platform every 10 packages. Every
25 packages it also has a cycle between packages of each of these shapes:

- a ring of three packages,
- two packages, where only an extra closes the cycle, e.g. `litellm` and
  `semantic-router`,
- two packages, where the cycle exists only on Linux because of a marker,
- a package with a cycle with each of five other packages, e.g. an old
  `sphinx`.

With `--forks-list-both`, the forks depend on both versions of the forked
packages with contradictory markers, which uv does not write, but which stresses
the markers of the hub graph.

The cycles between packages are the `experimental_requirement_cycles` of
the hub, because Bazel cannot analyze them otherwise. `gen_synth_lock.py` writes
them to `<fixture>/cycles.json`. `:cycles_test_<fixture>` computes the cycles of
the uv.lock file of a fixture, see `requirement_cycles.py`, and fails if they are
not the declared ones, e.g. after an update of the packages.

## Running

```
bazel build //tests/pypi/graph_harness/bench:metrics_dev
bazel run //tests/pypi/graph_harness/bench:report -- \
    $PWD/bazel-bin/tests/pypi/graph_harness/bench/metrics_dev.json
```

`:metrics_<fixture>` writes the metrics of a fixture as
`metrics_<fixture>.json` and `:metrics` merges all fixtures into
`metrics.json`. `:report` prints the metrics of one file as a markdown table
per fixture. With two files, base and head, it prints the base, the head and
their difference for each metric, and how many of the exact metrics are
unchanged.

The action (`collect.py`) copies its declared inputs into a temporary workspace
next to its output: the `//:distribution` files of rules_python, the harness
extension, the dummy wheels, `.bazelversion` and the uv.lock file. The workspace
has a root module with the hub, which depends on the copy of rules_python with a
`local_path_override`. Then the action runs the bazelisk binary of
`@bazel_binaries_bazelisk`, which runs the Bazel of the copied `.bazelversion`,
on a new server, with its own output root, `HOME` and `TMPDIR` and without rc
files:

1. `bazel query @bench_<fixture>//:BUILD.bazel`: the module extension.
2. `bazel query @bench_<fixture>//...`: the loading of the hub packages.
3. `bazel build --nobuild //:warmup`: the analysis of a `py_library`, so
   that the toolchains are not a part of the next step.
4. `bazel build --nobuild @bench_<fixture>//...`: the analysis of the hub,
   which fetches and analyzes the whl repositories that it points to.
5. `bazel mod show_extension`: the repositories that the extension creates.
6. `bazel query` of the packages of all whl repositories, the repositories
   of step 5 without the hub.
7. `bazel query --max_computation_steps=1` of the hub and then of the whl
   repositories: each package fails to load with the number of its Starlark
   steps. `bazel query --output=package` lists the packages before that, and
   the action fails if one of them has no steps.

Each command has a timeout of 30 minutes, so that a hung fetch fails the
action.

The nested server shares the repository cache of Bazel's default output
user root, `<cache>/bazel/_bazel_<user>/cache/repos/v1`, and bazelisk
shares the downloads of the user, `BAZELISK_HOME` or `<cache>/bazelisk`,
which are not a part of the cache key. `<cache>` is `XDG_CACHE_HOME`, or
`~/Library/Caches` on macOS and `~/.cache` on Linux, like Bazel does, but
bazelisk ignores `XDG_CACHE_HOME` on macOS. The environment of the action
is fixed, so set `XDG_CACHE_HOME` or `BAZELISK_HOME` with `--action_env`
for the action to see them. The action runs locally without a sandbox, because the nested
Bazel writes to these caches, and needs the network for the registry and for
bazelisk. The nested server has a heap of 1 GiB, see `collect.py`.

## Metrics

The exact metrics are the same on each run with the same Bazel version and
host platform: the repositories that the extension creates (from `bazel
mod show_extension`, because the extension is reproducible like `pip`, so
the lockfile does not list them) and that each step fetches, the files
and bytes of the hub repository, the hub packages, targets and their
Starlark steps, the targets of the whl repositories, their packages and
Starlark steps, the targets that the analysis configures and the number of
configurations. The noisy metrics depend on the machine: the wall time of
each step, the peak memory of the extension and the retained heap after
each step.

## Comparing branches

The baselines come from CI: on each push to `main` that can change the metrics,
`.github/workflows/pypi_bench.yaml` builds `:metrics`, the metrics of all
fixtures, and uploads them as the artifact `pypi-bench-metrics-<commit>` for 90
days. On a pull request, it builds the metrics of the head, downloads the
artifact of the merge base with `main`, or of the nearest older commit of `main`
that has one, and writes the report to the job summary.
`pypi_bench_comment.yaml` then posts it as one comment on the pull request,
which it updates on each run. The comment names the measured commit, because the
pull request may have newer ones. If the exact metrics of each fixture equal the
baseline, it posts no comment and only updates an existing one to say so.

Locally, build the metrics on each branch, copy them aside and compare
them:

```
git checkout main
bazel build //tests/pypi/graph_harness/bench:metrics_dev
cp bazel-bin/tests/pypi/graph_harness/bench/metrics_dev.json /tmp/base.json
git checkout my-branch
bazel build //tests/pypi/graph_harness/bench:metrics_dev
bazel run //tests/pypi/graph_harness/bench:report -- /tmp/base.json \
    $PWD/bazel-bin/tests/pypi/graph_harness/bench/metrics_dev.json
```

The metrics are cached by the content of the declared inputs, including the
dummy wheels, which are cached by the uv.lock file, `gen_wheels.py` and the
`zipper` of the Bazel version, so building them again for a commit that was
measured is a cache hit with a disk or remote cache. The environment of the
action is fixed, so the shell environment, e.g. `PATH`, is not a part of the
cache key, except for the `XDG_CACHE_HOME` and `BAZELISK_HOME` of
`--action_env`. The base and the head need the same host platform, because the
bazelisk binary and the tools are built for it. The state of the registry is not
a part of the cache key either, so the cached metrics of a commit can be stale
after the registry changes, e.g. after a yanked version.