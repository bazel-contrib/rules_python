"""Rules that measure the uv.lock hub benchmarks, see README.md."""

# The bazelisk binary that runs the nested Bazel.
_BAZELISK = Label("@bazel_binaries_bazelisk//:bazelisk")

# The environment of the action. It is fixed, so that the shell environment
# of the outer Bazel, e.g. `PATH`, is not a part of the cache key. The nested
# Bazel is the declared bazelisk binary, not the `bazel` of `PATH`.
_ENV = {
    # keep-sorted start
    "PATH": "/usr/bin:/bin",
    # keep-sorted end
}

# dict[str fixture, Label uv.lock]: the uv.lock file of each fixture, see
# README.md.
_FIXTURES = {
    # keep-sorted start
    "dev": Label("//dev:uv.lock"),
    "examples_bzlmod": Label("//examples:bzlmod/uv.lock"),
    "lerobot": Label("//tests/pypi/graph_harness:cases/lerobot/uv.lock"),
    "litellm": Label("//tests/pypi/graph_harness:cases/litellm/uv.lock"),
    "pydantic_ai": Label("//tests/pypi/graph_harness:cases/pydantic_ai/uv.lock"),
    "sphinxdocs": Label("@sphinxdocs//dev:uv.lock"),
    "synth": Label(":synth/uv.lock"),
    "synth_forks": Label(":synth_forks/uv.lock"),
    # keep-sorted end
}

_GEN_SYNTH_LOCK = Label(":gen_synth_lock")

# dict[str fixture, str args]: the arguments of gen_synth_lock.py, which
# writes `<fixture>/uv.lock`.
_SYNTH = {
    # keep-sorted start
    "synth": "1000",
    "synth_forks": "200 --forks-list-both",
    # keep-sorted end
}

# The file that `git archive` writes the version of the commit into, see
# //:.gitattributes.
_VERSIONED_FILE = "python/features.bzl"

def _resource_set(_os, _inputs):
    # Limit the concurrency on small hosts, so that the nested servers do not
    # run out of memory. A nested server has a heap of 1 GiB, see collect.py.
    return {"cpu": 8, "memory": 2048}

def _without_version(ctx, file):
    """Reset the version that `git archive` writes into a file.

    Then a commit has the same cache key in a git checkout and in an export.
    """
    out = ctx.actions.declare_file(ctx.label.name + "/" + file.short_path)
    ctx.actions.run_shell(
        inputs = [file],
        outputs = [out],
        command = (
            "sed -E 's/^_VERSION_PRIVATE = .*/_VERSION_PRIVATE = \"\"/' " +
            "\"$1\" > \"$2\""
        ),
        arguments = [file.path, out.path],
        mnemonic = "BenchWithoutVersion",
    )
    return out

def _bench_metrics_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")

    # The `<exec path>\t<path in the copy>` lines of the files to copy.
    copies = []
    srcs = []
    for file in ctx.files._srcs:
        dest = file.short_path
        if dest == _VERSIONED_FILE:
            file = _without_version(ctx, file)
        srcs.append(file)
        copies.append("{}\t{}".format(file.path, dest))
    files_list = ctx.actions.declare_file(ctx.label.name + ".files")
    ctx.actions.write(files_list, "\n".join(copies) + "\n")

    args = ctx.actions.args()
    args.add("measure")
    args.add(ctx.attr.fixture, format = "--fixture=%s")
    args.add(ctx.file.uv_lock, format = "--uv-lock=%s")
    args.add(ctx.file._bazelversion, format = "--bazelversion=%s")
    args.add(ctx.executable.bazelisk, format = "--bazel=%s")
    args.add(out, format = "--out=%s")
    args.add(files_list, format = "--files=%s")

    ctx.actions.run(
        executable = ctx.executable._collect,
        arguments = [args],
        env = _ENV,
        inputs = srcs + [
            ctx.file.uv_lock,
            ctx.file._bazelversion,
            files_list,
        ],
        tools = [ctx.executable.bazelisk],
        outputs = [out],
        mnemonic = "BenchMetrics",
        progress_message = "Benchmarking the uv.lock hub of %{label}",
        execution_requirements = {
            # The nested Bazel needs the caches of the local machine.
            "no-remote-exec": "1",
            # The nested Bazel writes to the repository cache and bazelisk
            # writes to its download cache, both outside of the sandbox.
            "no-sandbox": "1",
            # The nested Bazel reads the registry and bazelisk downloads
            # Bazel. The state of the registry is not a part of the cache
            # key, see README.md.
            "requires-network": "1",
        },
        resource_set = _resource_set,
    )
    return [DefaultInfo(files = depset([out]))]

bench_metrics = rule(
    implementation = _bench_metrics_impl,
    attrs = {
        "bazelisk": attr.label(
            allow_single_file = True,
            cfg = "exec",
            executable = True,
            mandatory = True,
            doc = "The bazelisk binary that runs the nested Bazel.",
        ),
        "fixture": attr.string(
            mandatory = True,
            doc = "The name of the fixture, the hub is `@bench_<fixture>`.",
        ),
        "uv_lock": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The uv.lock file of the hub.",
        ),
        "_bazelversion": attr.label(
            allow_single_file = True,
            default = "//:.bazelversion",
        ),
        "_collect": attr.label(
            cfg = "exec",
            default = ":collect",
            executable = True,
        ),
        # The files of the rules_python module that the nested workspace
        # uses. They are the cache key of the metrics, so all files that
        # affect them must be here.
        "_srcs": attr.label_list(
            allow_files = True,
            default = [
                "//:distribution",
                "//tests/pypi/graph_harness:extension.bzl",
            ],
        ),
    },
    doc = """
Measure the hub of a uv.lock file with a nested Bazel and write the metrics
as `<name>.json`, see README.md.
""",
)

def _bench_metrics_merge_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")
    args = ctx.actions.args()
    args.add("merge")
    args.add(out, format = "--out=%s")
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        executable = ctx.executable._collect,
        arguments = [args],
        inputs = ctx.files.srcs,
        outputs = [out],
        mnemonic = "BenchMetricsMerge",
        progress_message = "Merging the benchmark metrics of %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

bench_metrics_merge = rule(
    implementation = _bench_metrics_merge_impl,
    attrs = {
        "srcs": attr.label_list(
            allow_files = [".json"],
            mandatory = True,
            doc = "The metrics of the fixtures.",
        ),
        "_collect": attr.label(
            cfg = "exec",
            default = ":collect",
            executable = True,
        ),
    },
    doc = "Merge the metrics of `bench_metrics` targets into `<name>.json`.",
)

def bench_metrics_targets(name):
    """Define the targets of the benchmarks of all fixtures.

    They are a genrule per synthetic lock, a `bench_metrics` target
    `metrics_<fixture>` per fixture and a `bench_metrics_merge` target of
    all fixtures. All of them are `manual`.

    Args:
        name: {type}`str` the name of the merged metrics target.
    """
    for fixture, args in _SYNTH.items():
        native.genrule(
            name = fixture + "_uv_lock",
            outs = [fixture + "/uv.lock"],
            cmd = "$(execpath {}) {} > $@".format(_GEN_SYNTH_LOCK, args),
            tags = ["manual"],
            tools = [_GEN_SYNTH_LOCK],
        )

    metrics = []
    for fixture, uv_lock in _FIXTURES.items():
        bench_metrics(
            name = "metrics_" + fixture,
            bazelisk = _BAZELISK,
            fixture = fixture,
            tags = ["manual"],
            uv_lock = uv_lock,
        )
        metrics.append(":metrics_" + fixture)

    bench_metrics_merge(
        name = name,
        srcs = metrics,
        tags = ["manual"],
    )
