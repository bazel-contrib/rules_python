# Copyright 2025 The Bazel Authors. All rights reserved.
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

"""Evaluate the PEP 508 environment markers.

The parsing and the evaluation is done by `pypackaging.bzl`, this module adds
`evaluate` for the full and the partial evaluation. The latter is used to
evaluate what is known when the repositories are created (e.g. the `extra`)
and to leave the rest for the analysis phase. `prepare` and
`evaluate_prepared` evaluate many markers against the same env, which is
prepared once.

The values are compared as they are, the same as `packaging` and `uv` do it,
e.g. `arm64` and `aarch64` are not the same `platform_machine`.
"""

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")

def prepare(env):
    """Prepare an env to evaluate many markers against it.

    Args:
        env: {type}`dict[str, str | list[str]]` The environment, see
            {obj}`evaluate`.

    Returns:
        {type}`struct` an opaque value to pass to {obj}`evaluate_prepared`.
    """
    return pypackaging.markers.prepare_environment(env)

def evaluate(marker, *, env, strict = True):
    """Evaluate the marker against a given env.

    Args:
        marker: {type}`str` The string marker to evaluate.
        env: {type}`dict[str, str | list[str]]` The environment to evaluate
            the marker against. The values of `extras` and
            `dependency_groups` are lists of names.
        strict: {type}`bool` A setting to not fail on missing values in the env.

    Returns:
        The {type}`bool | str` If the marker is compatible with the given env.
        If `strict` is `False`, then the output type is `str` if a part of the
        marker could not be evaluated and it will represent the remaining
        expression.
    """
    tree = pypackaging.markers.parse(marker)
    if strict:
        return pypackaging.markers.evaluate(tree, env)

    result = pypackaging.markers.evaluate_partial(tree, env)
    if types.is_bool(result):
        return result

    return pypackaging.markers.to_string(result)

def evaluate_prepared(marker, *, prepared, cache = None):
    """Evaluate the marker against a prepared env.

    Args:
        marker: {type}`str` The string marker to evaluate.
        prepared: {type}`struct` The env returned by {obj}`prepare`.
        cache: {type}`dict[str, list[tuple | list | str]] | None` The parsed
            marker trees by the marker string, it is modified in place, so
            that each marker is parsed once when evaluating many markers.

    Returns:
        {type}`bool` If the marker is compatible with the env.
    """
    if cache == None:
        return pypackaging.markers.evaluate_prepared(
            pypackaging.markers.parse(marker),
            prepared,
        )
    if marker not in cache:
        cache[marker] = pypackaging.markers.parse(marker)
    return pypackaging.markers.evaluate_prepared(cache[marker], prepared)
