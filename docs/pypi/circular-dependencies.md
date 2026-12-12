:::{default-domain} bzl
:::

# Circular dependencies

Sometimes PyPI packages contain dependency cycles. For instance, a particular
version of `sphinx` (this is no longer the case in the latest version as of
2024-06-02) depends on `sphinxcontrib-serializinghtml`. When using them as
`requirement()`s, ala

```starlark
py_binary(
    name = "doctool",
    ...
    deps = [
        requirement("sphinx"),
    ],
)
```

Bazel will protest because it doesn't support cycles in the build graph --

```
ERROR: .../external/pypi_sphinxcontrib_serializinghtml/BUILD.bazel:44:6: in alias rule @pypi_sphinxcontrib_serializinghtml//:pkg: cycle in dependency graph:
    //:doctool (...)
    @pypi//sphinxcontrib_serializinghtml:pkg (...)
.-> @pypi_sphinxcontrib_serializinghtml//:pkg (...)
|   @pypi_sphinxcontrib_serializinghtml//:_pkg (...)
|   @pypi_sphinx//:pkg (...)
|   @pypi_sphinx//:_pkg (...)
`-- @pypi_sphinxcontrib_serializinghtml//:pkg (...)
```

The `experimental_requirement_cycles` attribute allows you to work around these
issues by specifying groups of packages which form cycles. `pip_parse` will
transparently fix the cycles for you and provide the cyclic dependencies
simultaneously.

```starlark
    ...
    experimental_requirement_cycles = {
        "sphinx": [
            "sphinx",
            "sphinxcontrib-serializinghtml",
        ]
    },
)
```

`pip_parse` supports fixing multiple cycles simultaneously, however, cycles must
be distinct. `apache-airflow`, for instance, has dependency cycles with a number
of its optional dependencies, which means those optional dependencies must all
be a part of the `airflow` cycle. For instance:

```starlark
    ...
    experimental_requirement_cycles = {
        "airflow": [
            "apache-airflow",
            "apache-airflow-providers-common-sql",
            "apache-airflow-providers-postgres",
            "apache-airflow-providers-sqlite",
        ]
    }
)
```

## Extras and platforms

The members of a group are written like requirements: the name of the
package, optionally with extras and with an environment marker.

```starlark
    ...
    experimental_requirement_cycles = {
        "foo": [
            "foo",
            "foo[bar]; sys_platform == 'linux'",
            "baz",
        ]
    }
)
```

The packages of a group never depend on each other directly, whatever their
extras and on all of the platforms. Instead, all of the targets of the
packages of the group, e.g. `@pypi//foo`, `@pypi//foo:[other]` and
`@pypi//baz`, include the library of the group, which has its members:

* A member without extras, e.g. `foo`, is the package without extras.
* A member with an extra, e.g. `foo[bar]`, is the package with the
  dependencies of that extra. If a package of the group depends on an extra
  of another package of the group, e.g. `baz` depends on `foo[bar]`, then list
  the extra as a member. A warning that asks to add it is printed otherwise,
  because the dependencies of the extra would be missing. On the platforms
  where the lock file does not have the extra, the package without extras is
  used.
* A member with a marker is only a part of the library of the group on the
  platforms that the marker matches. A member without a marker is a part of
  it on all of the platforms that the package is locked for.

Without the markers every package of the group brings all of the members,
which can be more than an installer would install. For example, if `baz`
depends on `foo` on all of the platforms, but `foo` depends on `baz` only on
Linux, then `@pypi//foo` brings `baz` on all of the platforms. To be precise,
give `baz` the marker of the platforms where the other members depend on it:

```starlark
    ...
    experimental_requirement_cycles = {
        "foo": [
            "foo",
            "baz; sys_platform == 'linux'",
        ]
    }
)
```

The targets of a package always include the package itself with the extras
that are requested for the platform, so `@pypi//baz` is not affected by its
own marker. A marker that is too narrow results in missing dependencies,
because the dependencies between the packages of the group are not used.

Only the listed members are in the group. A member with an extra does not add
the package without extras, e.g. with only `foo[bar]; sys_platform == 'linux'`
in the group, `foo` is not a part of the library of the group on the other
platforms. List `foo` as well if the other members depend on it there.

There are no `whl` targets for the extras, and `@pypi//foo:whl` includes the
wheels of all of the packages of the group that are locked for the platform,
the extras and the markers of the members are not used. The markers are only
supported with bzlmod, they are ignored in `WORKSPACE`.

Because the packages of a group do not depend on each other on any platform,
`bazel query`, which follows all of the branches of the `select` expressions,
does not find cycles between them, also when the cycle is only there on some
platforms or for some extras. A cycle that goes through a package that is not
in the group is still an error, so all of the packages of a cycle have to be
in one group.

## Removing a dependency

Alternatively, one could resolve the cycle by removing one leg of it.

For example, while `apache-airflow-providers-sqlite` is "baked into" the Airflow
package, `apache-airflow-providers-postgres` is not and is an optional feature.
Rather than listing `apache-airflow[postgres]` in your `requirements.txt`, which
would expose a cycle via the extra, one could either _manually_ depend on
`apache-airflow` and `apache-airflow-providers-postgres` separately as
requirements. Bazel rules which need only `apache-airflow` can take it as a
dependency, and rules which explicitly want to mix in
`apache-airflow-providers-postgres` now can.

Alternatively, one could use `rules_python`'s patching features to remove one
leg of the dependency manually, for instance, by making
`apache-airflow-providers-postgres` not explicitly depend on `apache-airflow` or
perhaps `apache-airflow-providers-common-sql`.

:::{versionadded} VERSION_NEXT_FEATURE
Support for the extras and the environment markers of the members of the
groups.
:::
