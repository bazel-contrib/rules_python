# Copyright 2024 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Helper functions to deprecation utilities.
"""

load("@rules_python_internal//:rules_python_config.bzl", "config")
load(":envvars.bzl", "envvars")

_DEPRECATION_MESSAGE = """
The '{name}' symbol in '{old_load}'
is deprecated. It is an alias to the regular rule; use it directly instead:

load("{new_load}", "{name}")

{snippet}
"""

def _symbol(kwargs, *, symbol_name, new_load, old_load, snippet = ""):
    """An internal function to propagate the deprecation warning.

    This is not an API that should be used outside `rules_python`.

    Args:
        kwargs: Arguments to modify.
        symbol_name: {type}`str` the symbol name that is deprecated.
        new_load: {type}`str` the new load location under `//`.
        old_load: {type}`str` the symbol import location that we are deprecating.
        snippet: {type}`str` the usage snippet of the new symbol.

    Returns:
        The kwargs to be used in the macro creation.
    """

    if config.enable_deprecation_warnings:
        deprecation = _DEPRECATION_MESSAGE.format(
            name = symbol_name,
            old_load = old_load,
            new_load = new_load,
            snippet = snippet,
        )
        if kwargs.get("deprecation"):
            deprecation = kwargs.get("deprecation") + "\n\n" + deprecation
        kwargs["deprecation"] = deprecation
    return kwargs

def _should_fail(*, is_root, fail_on_deprecation = None):
    """Whether a deprecation warning should fail the build.

    Only the warnings about the root module, or the main repository in
    WORKSPACE builds, fail: the dependencies cannot be changed by the user.

    Args:
        is_root: {type}`bool` whether the warning is about the root module.
        fail_on_deprecation: {type}`bool | None` whether deprecations are
            errors. If `None`, the {envvar}`RULES_PYTHON_FAIL_ON_DEPRECATION`
            environment variable decides.

    Returns:
        {type}`bool` True if the build should fail.
    """
    if fail_on_deprecation == None:
        fail_on_deprecation = config.fail_on_deprecation
    return is_root and fail_on_deprecation

def _warn(message, *, is_root, fail_on_deprecation = None):
    """Print a deprecation warning, or fail if deprecations are errors.

    Set {envvar}`RULES_PYTHON_FAIL_ON_DEPRECATION` to `1` to turn the
    warnings about the root module into errors, e.g. in CI to keep a
    workspace free of deprecated functionality.

    Args:
        message: {type}`str` the warning to print.
        is_root: {type}`bool` whether the warning is about the root module,
            or the main repository in WORKSPACE builds. Only those fail.
        fail_on_deprecation: {type}`bool | None` whether deprecations are
            errors. If `None`, the {envvar}`RULES_PYTHON_FAIL_ON_DEPRECATION`
            environment variable decides.
    """
    if _should_fail(
        is_root = is_root,
        fail_on_deprecation = fail_on_deprecation,
    ):
        fail(message + "\n\nThis is an error because {}=1 is set.".format(
            envvars.FAIL_ON_DEPRECATION,
        ))

    # buildifier: disable=print
    print(message)

with_deprecation = struct(
    should_fail = _should_fail,
    symbol = _symbol,
    warn = _warn,
)
