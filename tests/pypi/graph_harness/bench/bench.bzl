"""Rules that measure the uv.lock hub benchmarks, see README.md."""

# The startup flags of the nested Bazel server. It runs while the outer
# server runs, so its heap is limited.
_STARTUP_FLAGS = [
    "--host_jvm_args=-Xmx1g",
    "--host_jvm_args=-Djava.net.preferIPv4Stack=true",
]

# The environment of the action. It is fixed, so that the shell environment
# of the outer Bazel, e.g. `PATH`, is not a part of the cache key. The nested
# Bazel is the declared bazelisk binary, not the `bazel` of `PATH`.
_ENV = {
    "PATH": "/usr/bin:/bin",
}

# The variables of `--action_env` that the action uses, see README.md.
_ACTION_ENV = [
    "BENCH_BAZELISK_HOME",
    "BENCH_REPOSITORY_CACHE",
]

# The file that `git archive` writes the version of the commit into, see
# //:.gitattributes.
_VERSIONED_FILE = "python/features.bzl"

def _resource_set(_os, _inputs):
    # Ask for most of the machine, so that the benchmarks mostly run one at a
    # time and do not run out of memory.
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
    for file in ctx.files.srcs:
        dest = file.short_path
        if dest == _VERSIONED_FILE:
            file = _without_version(ctx, file)
        srcs.append(file)
        copies.append("{}\t{}".format(file.path, dest))
    files_list = ctx.actions.declare_file(ctx.label.name + ".files")
    ctx.actions.write(files_list, "\n".join(copies) + "\n")

    args = ctx.actions.args()
    args.add("measure")
    args.add("--fixture", ctx.attr.fixture)
    args.add("--uv-lock", ctx.file.uv_lock)
    args.add("--bazelversion", ctx.file._bazelversion)
    args.add("--bazel", ctx.executable._bazelisk)
    args.add("--out", out)
    args.add_all(ctx.attr.startup_flags, format_each = "--startup=%s")
    args.add("--files", files_list)

    env = dict(_ENV)
    for key in _ACTION_ENV:
        if key in ctx.configuration.default_shell_env:
            env[key] = ctx.configuration.default_shell_env[key]

    ctx.actions.run(
        executable = ctx.executable._collect,
        arguments = [args],
        env = env,
        inputs = srcs + [
            ctx.file.uv_lock,
            ctx.file._bazelversion,
            files_list,
        ],
        tools = [ctx.executable._bazelisk],
        outputs = [out],
        mnemonic = "BenchMetrics",
        progress_message = "Benchmarking the uv.lock hub of %{label}",
        # The nested Bazel uses the network for the registry and must run
        # locally, but its result can be cached.
        execution_requirements = {
            "no-remote-exec": "1",
            "no-sandbox": "1",
            "requires-network": "1",
        },
        resource_set = _resource_set,
    )
    return [DefaultInfo(files = depset([out]))]

bench_metrics = rule(
    implementation = _bench_metrics_impl,
    attrs = {
        "fixture": attr.string(
            mandatory = True,
            doc = "The name of the fixture, the hub is `@bench_<fixture>`.",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            default = [
                "//:distribution",
                "//tests/pypi/graph_harness:extension.bzl",
            ],
            doc = """\
The files of the rules_python module that the nested workspace uses. They
are the cache key of the metrics, so all files that affect them must be here.
""",
        ),
        "startup_flags": attr.string_list(
            default = _STARTUP_FLAGS,
            doc = "The startup flags of the nested Bazel.",
        ),
        "uv_lock": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The uv.lock file of the hub.",
        ),
        "_bazelisk": attr.label(
            allow_single_file = True,
            cfg = "exec",
            default = "@bazel_binaries_bazelisk//:bazelisk",
            executable = True,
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
    },
    doc = """\
Measure the hub of a uv.lock file with a nested Bazel and write the metrics
as `<name>.json`, see README.md.
""",
)

def _bench_metrics_merge_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")
    args = ctx.actions.args()
    args.add("merge")
    args.add("--out", out)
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
