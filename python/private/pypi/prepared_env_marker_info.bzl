"""Provider for the env that the environment markers are evaluated against."""

PreparedEnvMarkerInfo = provider(
    doc = """
The complete environment marker env of the target configuration.

The env is computed and prepared once per configuration, so that every
`env_marker_setting` only evaluates its expression.
""",
    fields = {
        "env": """
:type: dict[str, str | list[str]]

The values of the environment markers, with the values from the toolchain and
the defaults for the missing values. It is kept for the tests and debugging,
the evaluation uses `prepared`.
""",
        "prepared": """
:type: struct

The `env` prepared by `pep508_evaluate.prepare` for the evaluation.
""",
    },
)
