"""Names of the environment variables read by repository rules and extensions.

This file must not load anything, so that it can be loaded from anywhere.

See `docs/environment-variables.md` for what each variable does.
"""

envvars = struct(
    # keep-sorted start
    BZLMOD_DEBUG = "RULES_PYTHON_BZLMOD_DEBUG",
    DEPRECATION_WARNINGS = "RULES_PYTHON_DEPRECATION_WARNINGS",
    # Internal and undocumented: fails the rules_python CI on deprecations.
    FAIL_ON_DEPRECATION = "RULES_PYTHON_FAIL_ON_DEPRECATION",
    PIP_ISOLATED = "RULES_PYTHON_PIP_ISOLATED",
    PYCACHE_DIR = "RULES_PYTHON_PYCACHE_DIR",
    PYPI_HUB_RESERVED = "RULES_PYTHON_PYPI_HUB_RESERVED",
    REPO_DEBUG = "RULES_PYTHON_REPO_DEBUG",
    REPO_DEBUG_VERBOSITY = "RULES_PYTHON_REPO_DEBUG_VERBOSITY",
    # A template; format it with `version`, `os` and `arch`.
    REPO_TOOLCHAIN_TEMPLATE = "RULES_PYTHON_REPO_TOOLCHAIN_{version}_{os}_{arch}",
    # keep-sorted end
)
