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

"""This module is for implementing PEP508 compliant METADATA deps parsing.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")

def deps(
        name,
        *,
        requires_dist,
        extras = [],
        excludes = [],
        include = []):
    """Parse the RequiresDist from wheel METADATA

    Args:
        name: {type}`str` the name of the wheel.
        requires_dist: {type}`list[str]` the list of RequiresDist lines from the
            METADATA file.
        excludes: {type}`list[str]` what packages should we exclude.
        include: {type}`list[str]` what packages should we exclude. If it is not
            specified, then we will include all deps from `requires_dist`.
        extras: {type}`list[str]` the requested extras to generate targets for.

    Returns:
        A struct with attributes:
        * deps: {type}`list[str]` dependencies to include unconditionally.
        * deps_select: {type}`dict[str, list[str]]` dependencies to include on particular
              subset of target platforms.
    """
    if not requires_dist:
        return struct(
            deps = [],
            deps_select = {},
        )

    reqs = sorted(
        [requirement(r) for r in requires_dist],
        key = lambda x: "{}:{}:".format(x.name, sorted(x.extras), x.marker),
    )
    deps = {}
    deps_select = {}
    name = normalize_name(name)
    want_extras = _resolve_extras(name, reqs, extras)
    include = [normalize_name(n) for n in include]

    # drop self edges
    excludes = [name] + [normalize_name(x) for x in excludes]

    reqs_by_name = {}

    for req in reqs:
        if req.name_ in excludes:
            continue

        if include and req.name_ not in include:
            continue

        reqs_by_name.setdefault(req.name, []).append(req)

    for name, reqs in reqs_by_name.items():
        _add_reqs(
            deps,
            deps_select,
            normalize_name(name),
            reqs,
            extras = want_extras,
        )

    return struct(
        deps = sorted(deps),
        deps_select = {
            d: markers
            for d, markers in sorted(deps_select.items())
        },
    )

def _add(deps, deps_select, dep, markers = None):
    dep = normalize_name(dep)

    if not markers:
        deps[dep] = True
    elif len(markers) == 1:
        deps_select[dep] = markers[0]
    else:
        deps_select[dep] = "({})".format(") or (".join(sorted(markers)))

def _resolve_extras(self_name, reqs, extras):
    """Resolve extras which are due to depending on self[some_other_extra].

    Some packages may have cyclic dependencies resulting from extras being used, one example is
    `etils`, where we have one set of extras as aliases for other extras
    and we have an extra called 'all' that includes all other extras.

    Example: github.com/google/etils/blob/a0b71032095db14acf6b33516bca6d885fe09e35/pyproject.toml#L32.

    The requirement on the package itself may have more than the `extra` in
    its marker, e.g. `foo[b]; extra == "all" and python_version >= "3.10"`.
    The rest of such a marker is ANDed along the chain of the extras and
    with the markers of the requirements of the extra, so that the
    dependencies are selected only on the platforms where the marker holds.

    The conditions of each extra are computed with a fixed point: an extra
    keeps only the conditions that are not implied by another one of its
    conditions, so a cycle or a second chain to the same extra under the
    same markers adds nothing and the number of conditions stays small.

    Args:
        self_name: {type}`str` the normalized name of the package.
        reqs: {type}`list[struct]` the parsed requirements.
        extras: {type}`list[str]` the requested extras.

    Returns:
        {type}`dict[str, list[tuple[str, ...]]]` the conditions under which
        each extra is wanted, see `_evaluate` for the format. The empty
        string is the package without extras.
    """
    self_reqs = [req for req in reqs if req.name_ == self_name]

    wanted = {}

    # The items are `(extra, condition)`, where the condition was added to
    # the extra in the previous round and is not propagated yet.
    todo = []
    for x in extras or [""]:
        if _add_condition(wanted, x, ()):
            todo.append((x, ()))

    # Every condition that is not implied by another one comes from a chain
    # of extras without a cycle, and the n-th round adds the conditions of
    # the chains of length n, so the number of rounds is bounded by the
    # number of the extras.
    max_rounds = len(todo) + 1
    for req in self_reqs:
        max_rounds += len(req.extras)

    for _ in range(max_rounds):
        if not todo:
            break

        next_todo = []
        for extra, condition in todo:
            if condition not in wanted[extra]:
                # A weaker condition has replaced it in the meantime.
                continue

            for req in self_reqs:
                for when in _evaluate(req, extra):
                    combined = _and(condition, when)
                    for x in req.extras:
                        if _add_condition(wanted, x, combined):
                            next_todo.append((x, combined))

        todo = next_todo

    return wanted

def _evaluate(req, extra):
    """Evaluate the marker of the requirement for an extra.

    Only the `extra` is known here, so the rest of the marker (e.g.
    `python_version >= "3.10"`) is returned unevaluated.

    Args:
        req: {type}`struct` the parsed requirement.
        extra: {type}`str` the extra to evaluate the marker for, the empty
            string is the package without extras.

    Returns:
        {type}`list[tuple[str, ...]]` the conditions under which the marker
        holds: the marker holds if all markers of any of the conditions
        hold. `[]` means never and `[()]` means always.
    """
    if not req.marker:
        return [()]

    result = evaluate(req.marker, env = {"extra": extra}, strict = False)
    if result == True:
        return [()]
    if result == False:
        return []
    return [(result,)]

def _and(condition, other):
    """AND two conditions.

    Args:
        condition: {type}`tuple[str, ...]` the markers that all need to
            hold, `()` means always.
        other: {type}`tuple[str, ...]` the markers that all need to hold.

    Returns:
        {type}`tuple[str, ...]` the markers of both conditions, without
        duplicates.
    """
    combined = list(condition)
    for marker in other:
        if marker not in combined:
            combined.append(marker)
    return tuple(combined)

def _implies(condition, other):
    """Check if a condition implies another one.

    Args:
        condition: {type}`tuple[str, ...]` the markers that all need to hold.
        other: {type}`tuple[str, ...]` the markers that all need to hold.

    Returns:
        {type}`bool` `True` if the markers of `other` are a subset of the
        markers of `condition`.
    """
    for marker in other:
        if marker not in condition:
            return False
    return True

def _add_condition(wanted, extra, condition):
    """Add a condition under which an extra is wanted.

    Args:
        wanted: {type}`dict[str, list[tuple[str, ...]]]` the conditions of
            each extra, it is modified in place.
        extra: {type}`str` the extra.
        condition: {type}`tuple[str, ...]` the markers that all need to hold.

    Returns:
        {type}`bool` `True` if the condition was added, `False` if one of
        the existing conditions of the extra already covers it.
    """
    conditions = wanted.get(extra, [])
    for existing in conditions:
        if _implies(condition, existing):
            return False

    kept = [c for c in conditions if not _implies(c, condition)]
    wanted[extra] = kept + [condition]
    return True

def _render(condition):
    """Render a condition as a marker.

    Args:
        condition: {type}`tuple[str, ...]` the markers that all need to hold,
            it must not be empty.

    Returns:
        {type}`str` the marker.
    """
    if len(condition) == 1:
        return condition[0]
    return " and ".join(["({})".format(m) for m in condition])

def _add_reqs(deps, deps_select, dep, reqs, *, extras):
    markers = {}
    for req in reqs:
        for x, conditions in extras.items():
            for when in _evaluate(req, x):
                for condition in conditions:
                    combined = _and(condition, when)
                    if not combined:
                        _add(deps, deps_select, dep)
                        return

                    markers[_render(combined)] = None

    if markers:
        _add(deps, deps_select, dep, sorted(markers))
