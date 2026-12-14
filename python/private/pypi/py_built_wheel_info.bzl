"""Provider for a Python wheel built in a Bazel build action."""

PyBuiltWheelInfo = provider(
    doc = """
Information about a wheel built in a build action.

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    fields = {
        "directory": """
:type: File

The `.whldir` directory artifact (`TreeArtifact`) containing the built `.whl` file
with its canonical PEP 427 filename.
""",
        "distribution": """
:type: str

The underscore-normalized Python distribution name produced by
`normalize_name()` (lowercase, runs of `-`/`.`/`_` collapsed to `_`,
matching PEP 427/625 filename prefixes, e.g. `foo_bar`).
""",
        "version": """
:type: str

The normalized PEP 440 version string (e.g. `1.2.3`).
""",
    },
)
