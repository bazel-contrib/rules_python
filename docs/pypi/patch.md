:::{default-domain} bzl
:::

# Patching wheels

Sometimes the wheels have to be patched to:
* Workaround the lack of a standard `site-packages` layout ({gh-issue}`2156`).
* Include certain PRs of your choice on top of wheels and avoid building from sdist.

You can patch the wheels by using the {attr}`pip.override.patches` attribute.

To patch a wheel file, use {attr}`pip.override.file`:

```starlark
pip.override(
    file = "requests-2.25.1-py2.py3-none-any.whl",
    patch_strip = 1,
    patches = ["//patches:requests.patch"],
)
```

To patch all of the wheels of a package, e.g. the wheels for each platform or
the wheels that are built from an sdist, use {attr}`pip.override.package`. It
can be limited to a version, written as `foo@1.2.3` or `foo==1.2.3`:

```starlark
pip.override(
    package = "matplotlib==3.9.0",
    patch_strip = 1,
    patches = ["//patches:matplotlib.patch"],
)
```

Both kinds of overrides can be limited to a hub with
{attr}`pip.override.hub_name`:

```starlark
pip.override(
    package = "matplotlib",
    hub_name = "my_deps",
    patch_strip = 1,
    patches = ["//patches:matplotlib.patch"],
)
```

An override of a package, a version or a wheel file that is not pinned in the
lock files of the hubs is an error, so that the patch does not silently stop
applying after a version bump. The lock files are checked for all platforms,
not only for {attr}`pip.parse.target_platforms`. A wheel that is built from an
sdist matches if its version is the pinned version.

If the patches depend on each other, note the order that they are applied in:
the {attr}`pip.override.file` overrides for all hubs, the `file` overrides for
a single hub, the `package` overrides for all hubs and then the `package`
overrides for a single hub.

:::{note}
The patches are applied with `patch_strip = 0` by default, so use
`patch_strip = 1` for patches created with `git diff`.
:::
