"""Provider for the env that the environment markers are evaluated against."""

PreparedEnvMarkerInfo = provider(
    doc = """
The complete environment marker env of the target configuration.

The env is computed and prepared once per configuration, so that every
`env_marker_setting` only evaluates its expression.
""",
    fields = {
        "prepared": """
:type: struct

The environment prepared by `pep508_evaluate.prepare` for evaluation.
""",
    },
)
