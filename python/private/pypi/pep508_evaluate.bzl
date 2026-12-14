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
what `rules_python` needs on top of it:

* The `platform_machine` aliases, so that e.g. `arm64` and `aarch64` mean the
  same thing.
* A single function for the full and the partial evaluation. The latter is
  used to evaluate what is known when the repositories are created (e.g. the
  `extra`) and to leave the rest for the analysis phase.
"""

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")

# These pairs mean the same hardware, but different values may be used on
# different host platforms.
_PLATFORM_MACHINE_ALIASES = {
    # keep-sorted start
    "amd64": "x86_64",
    "arm64": "aarch64",
    "i386": "x86_32",
    "i686": "x86_32",
    # keep-sorted end
}

# LINT.IfChange(marker_escapes)
# The characters that the parser does not accept as they are in a string
# literal. The backslash has to be the first one, so that the backslashes of
# the other escape sequences are not escaped again.
_ESCAPES = [
    ("\\", "\\\\"),
    ("\n", "\\n"),
    ("\r", "\\r"),
    ("\000", "\\x00"),
]
# LINT.ThenChange(//python/private/pypi/pep508_deps.bzl:marker_escapes)

def evaluate(marker, *, env, strict = True):
    """Evaluate the marker against a given env.

    Args:
        marker: {type}`str` The string marker to evaluate.
        env: {type}`dict[str, str]` The environment to evaluate the marker
            against.
        strict: {type}`bool` A setting to not fail on missing values in the env.

    Returns:
        The {type}`bool | str` If the marker is compatible with the given env.
        If `strict` is `False`, then the output type is `str` if a part of the
        marker could not be evaluated and it will represent the remaining
        expression.
    """
    tree = pypackaging.markers.parse(marker)
    machine = env.get("platform_machine")

    # The variable may also be spelled as `platform.machine`.
    if machine != None and "machine" in marker:
        tree = _map_comparisons(
            tree,
            lambda item: _with_platform_machine_alias(item, machine),
            max_depth = len(marker),
        )

    if strict:
        return pypackaging.markers.evaluate(tree, env)

    result = pypackaging.markers.evaluate_partial(tree, env)
    if types.is_bool(result):
        return result

    # The parser decodes the escape sequences of the string literals, but the
    # serializer does not encode them back.
    return pypackaging.markers.to_string(_map_comparisons(
        result,
        _with_escaped_strings,
        max_depth = len(marker),
    ))

def _map_comparisons(tree, fn, *, max_depth):
    """Copy the parsed marker with a function applied to each comparison.

    Args:
        tree: {type}`list[tuple | list | str]` the parsed marker.
        fn: {type}`callable` it is called with a `(lhs, op, rhs)` comparison
            tuple and returns the tuple to use instead.
        max_depth: {type}`int` the upper bound for the number of the
            parenthesized expressions in the marker.

    Returns:
        {type}`list[tuple | list | str]` a copy of the parsed marker.
    """
    result = []

    # The pairs of the list to copy and the list to copy it to.
    todo = [(tree, result)]
    for _ in range(max_depth + 1):
        if not todo:
            break

        src, dst = todo.pop()
        for item in src:
            if types.is_list(item):
                nested = []
                dst.append(nested)
                todo.append((item, nested))
            elif types.is_tuple(item):
                dst.append(fn(item))
            else:
                dst.append(item)

    return result

def _with_platform_machine_alias(item, machine):
    """Make the aliases of the machine compare equal to it.

    Only a literal that is an alias as a whole is changed, so the substring
    checks like `platform_machine in "i386,i686"` see the literal as written.

    Args:
        item: {type}`tuple[struct, str, struct]` a parsed `(lhs, op, rhs)`
            comparison tuple.
        machine: {type}`str` the `platform_machine` value in the env.

    Returns:
        {type}`tuple[struct, str, struct]` the comparison tuple, where the
        string operand that is compared with `platform_machine` is replaced
        with `machine` if both mean the same hardware.
    """
    lhs, op, rhs = item
    if lhs.type == "variable" and lhs.value == "platform_machine":
        return (lhs, op, _platform_machine(rhs, machine))
    if rhs.type == "variable" and rhs.value == "platform_machine":
        return (_platform_machine(lhs, machine), op, rhs)
    return item

def _platform_machine(value, machine):
    """Return the string AST node to compare with the machine.

    Args:
        value: {type}`struct` a parsed marker operand node (`type` and
            `value`).
        machine: {type}`str` the `platform_machine` value in the env.

    Returns:
        {type}`struct` a node with `machine` as the value if `value` is a
        string node that means the same hardware, otherwise `value`.
    """
    if value.type != "string":
        return value

    canonical = _PLATFORM_MACHINE_ALIASES.get(value.value, value.value)
    if canonical != _PLATFORM_MACHINE_ALIASES.get(machine, machine):
        return value

    return struct(
        # str: AST node kind ("string").
        type = value.type,
        # str: the machine name as it is spelled in the env.
        value = machine,
    )

def _with_escaped_strings(item):
    """Escape the string operands, so that the comparison can be parsed again.

    Args:
        item: {type}`tuple[struct, str, struct]` a parsed `(lhs, op, rhs)`
            comparison tuple.

    Returns:
        {type}`tuple[struct, str, struct]` the comparison tuple with the
        string operands escaped.
    """
    lhs, op, rhs = item
    return (_escaped(lhs), op, _escaped(rhs))

def _escaped(value):
    """Return a copy of a string AST node with its value escaped.

    Args:
        value: {type}`struct` a parsed marker operand node (`type` and
            `value`).

    Returns:
        {type}`struct` the operand node, where the characters that cannot be
        written as they are in a string literal are replaced with their
        escape sequences.
    """
    if value.type != "string":
        return value

    escaped = value.value
    for char, escape in _ESCAPES:
        escaped = escaped.replace(char, escape)

    # A literal cannot be quoted when it has both quote characters, so one of
    # them is written as an escape sequence.
    if "\"" in escaped and "'" in escaped:
        escaped = escaped.replace("'", "\\x27")
    if escaped == value.value:
        return value

    return struct(
        # str: AST node kind ("string").
        type = value.type,
        # str: the value as it is written in a string literal.
        value = escaped,
    )
