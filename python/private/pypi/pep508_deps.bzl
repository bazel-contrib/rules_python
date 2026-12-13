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

    Args:
        self_name: {type}`str` the normalized name of the package.
        reqs: {type}`list[struct]` the parsed requirements.
        extras: {type}`list[str]` the requested extras.

    Returns:
        {type}`dict[str, dict[str | None, None]]` the markers under which
        each extra is wanted, `None` means that it is always wanted. The
        empty string is the package without extras.
    """
    self_reqs = [req for req in reqs if req.name_ == self_name]

    # The items are `(extra, marker, path)`, where the path is the chain of
    # the extras that led to this extra, so that cycles can be skipped.
    todo = [(x, None, [x]) for x in (extras or [""])]
    wanted = {}

    # Every round extends the paths by one extra, and a path does not have
    # the same extra twice, so the number of rounds is bounded by the number
    # of the extras.
    max_rounds = len(todo) + 1
    for req in self_reqs:
        max_rounds += len(req.extras)

    for _ in range(max_rounds):
        if not todo:
            break

        next_todo = []
        for extra, marker, path in todo:
            markers = wanted.setdefault(extra, {})
            if None in markers or marker in markers:
                continue
            markers[marker] = None

            for req in self_reqs:
                m = _evaluate(req, extra)
                if m == False:
                    continue

                combined = _and(marker, m)
                for x in req.extras:
                    if x not in path:
                        next_todo.append((x, combined, path + [x]))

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
        {type}`bool | str` `True` or `False` if the marker could be fully
        evaluated, otherwise the partially evaluated marker.
    """
    if not req.marker:
        return True

    return evaluate(req.marker, env = {"extra": extra}, strict = False)

def _and(marker, other):
    """AND a marker, where `None` is always true, with an evaluated marker.

    Args:
        marker: {type}`str | None` the marker so far, `None` means always
            true.
        other: {type}`bool | str` the result of `_evaluate`, it must not
            be `False`.

    Returns:
        {type}`str | None` the combined marker, `None` means always true.
    """
    if other == True:
        return marker
    if marker == None:
        return other
    return "({}) and ({})".format(marker, other)

def _add_reqs(deps, deps_select, dep, reqs, *, extras):
    markers = {}
    for req in reqs:
        for x, wanted_if in extras.items():
            m = _evaluate(req, x)
            if m == False:
                continue

            for marker in wanted_if:
                combined = _and(marker, m)
                if combined == None:
                    _add(deps, deps_select, dep)
                    return

                markers[combined] = None

    if markers:
        _add(deps, deps_select, dep, sorted(markers))
