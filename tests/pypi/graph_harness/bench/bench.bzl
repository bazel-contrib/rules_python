"""Rules that measure the uv.lock hub benchmarks, see README.md."""

load("//python:pytest_test.bzl", "pytest_test")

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

# The variables of `--action_env` that the action gets, see `_bench_env`.
_CACHE_ENV = [
    # keep-sorted start
    "BAZELISK_HOME",
    "XDG_CACHE_HOME",
    # keep-sorted end
]

# dict[str fixture, Label uv.lock]: the uv.lock file of each fixture, see
# README.md. The `pypi_bench_*` files are downloaded at a pinned commit of
# their project, see //python/private:internal_dev_deps.bzl.
_FIXTURES = {
    # keep-sorted start
    "dev": Label("//dev:uv.lock"),
    "examples_bzlmod": Label("//examples:bzlmod/uv.lock"),
    "examples_bzlmod_multi_python": Label("//examples:bzlmod/uv.lock"),
    "lerobot": Label("@pypi_bench_lerobot_uv_lock//file"),
    "litellm": Label("@pypi_bench_litellm_uv_lock//file"),
    "pydantic_ai": Label("@pypi_bench_pydantic_ai_uv_lock//file"),
    "sphinxdocs": Label("@sphinxdocs//dev:uv.lock"),
    "synth": Label(":synth/uv.lock"),
    "synth_forks": Label(":synth_forks/uv.lock"),
    # keep-sorted end
}

# dict[str fixture, list[str]]: the Python versions of the hubs that are not
# only for `_DEFAULT_PYTHON_VERSIONS`.
_PYTHON_VERSIONS = {
    # keep-sorted start block=yes
    # The versions of the `pip` hub of examples/bzlmod/MODULE.bazel.
    "examples_bzlmod_multi_python": [
        "3.13",
        "3.14",
        "3.15",
    ],
    # keep-sorted end
}

_DEFAULT_PYTHON_VERSIONS = ["3.12"]

# The fixtures whose uv.lock file is downloaded.
_DOWNLOADED = [
    # keep-sorted start
    "lerobot",
    "litellm",
    "pydantic_ai",
    # keep-sorted end
]

_GEN_SYNTH_LOCK = Label(":gen_synth_lock")

# dict[str fixture, str args]: the arguments of gen_synth_lock.py, which
# writes `<fixture>/uv.lock` and `<fixture>/cycles.json`.
_SYNTH = {
    # keep-sorted start
    "synth": "1000",
    "synth_forks": "200 --forks-list-both",
    # keep-sorted end
}

def _resource_set(_os, _inputs):
    # Limit the concurrency on small hosts, so that the nested servers do not
    # run out of memory. A nested server has a heap of 1 GiB, see collect.py.
    return {"cpu": 8, "memory": 2048}

def _bench_env(ctx):
    """Return the environment of the action.

    It is `_ENV` and the `_CACHE_ENV` variables of `--action_env`, which tell
    collect.py the caches of the user to share with the nested Bazel. They
    are a part of the cache key only when they are set with `--action_env`.
    """
    env = dict(_ENV)
    for key in _CACHE_ENV:
        if key in ctx.configuration.default_shell_env:
            env[key] = ctx.configuration.default_shell_env[key]
    return env

def _bench_wheels_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.add(ctx.file.uv_lock, format = "--uv-lock=%s")
    args.add(ctx.executable._zipper, format = "--zipper=%s")
    args.add(out.path, format = "--out=%s")
    ctx.actions.run(
        executable = ctx.executable._gen_wheels,
        arguments = [args],
        inputs = [ctx.file.uv_lock],
        tools = [ctx.executable._zipper],
        outputs = [out],
        mnemonic = "BenchWheels",
        progress_message = "Writing the dummy wheels of %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

bench_wheels = rule(
    implementation = _bench_wheels_impl,
    attrs = {
        "uv_lock": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The uv.lock file of the hub.",
        ),
        "_gen_wheels": attr.label(
            cfg = "exec",
            default = ":gen_wheels",
            executable = True,
        ),
        "_zipper": attr.label(
            cfg = "exec",
            default = "@bazel_tools//tools/zip:zipper",
            executable = True,
        ),
    },
    doc = """
Write the dummy wheels of the whl repositories of a uv.lock hub into the
directory `<name>`, see README.md.
""",
)

def _bench_metrics_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")

    # The `<exec path>\t<path in the copy>` lines of the files to copy.
    copies = []
    for file in ctx.files._srcs:
        copies.append("{}\t{}".format(file.path, file.short_path))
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
    args.add(ctx.file.wheels.path, format = "--wheels=%s")
    args.add_all(ctx.attr.python_versions, format_each = "--python-version=%s")

    inputs = ctx.files._srcs + [
        ctx.file.uv_lock,
        ctx.file._bazelversion,
        ctx.file.wheels,
        files_list,
    ]
    if ctx.file.requirement_cycles:
        args.add(
            ctx.file.requirement_cycles,
            format = "--requirement-cycles=%s",
        )
        inputs.append(ctx.file.requirement_cycles)

    ctx.actions.run(
        executable = ctx.executable._collect,
        arguments = [args],
        env = _bench_env(ctx),
        inputs = inputs,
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
        "python_versions": attr.string_list(
            allow_empty = False,
            default = _DEFAULT_PYTHON_VERSIONS,
            doc = """
The Python versions of the hub, with a `parse` call each. The analysis is
measured for the first one.
""",
        ),
        "requirement_cycles": attr.label(
            allow_single_file = [".json"],
            doc = """
The JSON file of the `experimental_requirement_cycles` of the hub, for a
uv.lock file with dependency cycles between packages.
""",
        ),
        "uv_lock": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The uv.lock file of the hub.",
        ),
        "wheels": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The `bench_wheels` directory of the dummy wheels.",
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
        # affect them must be in `:bench_srcs`.
        "_srcs": attr.label_list(
            allow_files = True,
            default = [":bench_srcs"],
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

def _cycles_test(*, name, uv_lock, requirement_cycles, tags):
    """Test that the requirement cycles are the cycles of the uv.lock file.

    Args:
        name: {type}`str` the name of the test.
        uv_lock: {type}`Label` the uv.lock file.
        requirement_cycles: {type}`str | None` the JSON file of the cycles.
        tags: {type}`list[str]` the tags of the test.
    """
    data = [uv_lock]
    env = {
        "REQUIREMENT_CYCLES": "",
        "UV_LOCK": "$(rlocationpath {})".format(uv_lock),
    }
    if requirement_cycles:
        data.append(requirement_cycles)
        env["REQUIREMENT_CYCLES"] = "$(rlocationpath {})".format(
            requirement_cycles,
        )
    pytest_test(
        name = name,
        size = "small",
        srcs = ["fixture_cycles_test.py"],
        data = data,
        env = env,
        tags = tags,
        deps = [
            ":requirement_cycles",
            "//python/runfiles",
        ],
    )

def bench_metrics_targets(name):
    """Define the targets of the benchmarks of all fixtures.

    They are a genrule per synthetic lock, a `bench_wheels` target
    `wheels_<fixture>` and a `bench_metrics` target `metrics_<fixture>` per
    fixture and a `bench_metrics_merge` target `name`
    of all fixtures, which CI measures. All of them are `manual`. The
    `cycles_test_<fixture>` tests are `manual` only for the downloaded uv.lock
    files, which are pinned.

    Args:
        name: {type}`str` the name of the merged metrics target.
    """
    for fixture, args in _SYNTH.items():
        native.genrule(
            name = fixture + "_uv_lock",
            outs = [
                fixture + "/cycles.json",
                fixture + "/uv.lock",
            ],
            cmd = " ".join([
                "$(execpath {})".format(_GEN_SYNTH_LOCK),
                "--cycles-out=$(execpath {}/cycles.json)".format(fixture),
                args,
                "> $(execpath {}/uv.lock)".format(fixture),
            ]),
            tags = ["manual"],
            tools = [_GEN_SYNTH_LOCK],
        )

    metrics = []
    for fixture, uv_lock in _FIXTURES.items():
        requirement_cycles = None
        if fixture in _SYNTH:
            requirement_cycles = fixture + "/cycles.json"
        bench_wheels(
            name = "wheels_" + fixture,
            tags = ["manual"],
            uv_lock = uv_lock,
        )
        bench_metrics(
            name = "metrics_" + fixture,
            bazelisk = _BAZELISK,
            fixture = fixture,
            python_versions = _PYTHON_VERSIONS.get(
                fixture,
                _DEFAULT_PYTHON_VERSIONS,
            ),
            requirement_cycles = requirement_cycles,
            tags = ["manual"],
            uv_lock = uv_lock,
            wheels = ":wheels_" + fixture,
        )
        metrics.append(":metrics_" + fixture)
        _cycles_test(
            name = "cycles_test_" + fixture,
            uv_lock = uv_lock,
            requirement_cycles = requirement_cycles,
            tags = ["manual"] if fixture in _DOWNLOADED else [],
        )

    bench_metrics_merge(
        name = name,
        srcs = metrics,
        tags = ["manual"],
    )
