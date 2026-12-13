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

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")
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

    The conditions of each extra are computed with a fixed point. The
    conditions are simplified (see `_condition`), a chain whose markers
    contradict each other is dropped and an extra keeps only the conditions
    that are not implied by another one of its conditions, so that the
    number of the conditions stays small.

    Args:
        self_name: {type}`str` the normalized name of the package.
        reqs: {type}`list[struct]` the parsed requirements.
        extras: {type}`list[str]` the requested extras.

    Returns:
        {type}`dict[str, list[struct]]` the conditions under which each
        extra is wanted, see `_condition`. The empty string is the package
        without extras.
    """
    self_reqs = [req for req in reqs if req.name_ == self_name]

    wanted = {}

    # The items are `(extra, condition)`, where the condition was added to
    # the extra in the previous round and is not propagated yet.
    todo = []
    for x in extras or [""]:
        if _add_condition(wanted, x, _ALWAYS):
            todo.append((x, _ALWAYS))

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
                    if combined == None:
                        continue

                    for x in req.extras:
                        if _add_condition(wanted, x, combined):
                            next_todo.append((x, combined))

        todo = next_todo

    return wanted

# The variables that are compared as versions and are simplified to a single
# interval.
_VERSION_VARIABLES = [
    "implementation_version",
    "python_full_version",
    "python_version",
]

_VERSION_OPERATORS = ["<", "<=", "==", ">", ">="]

# The variables that are compared as strings and are simplified to a set of
# the allowed or the excluded values. The `platform_machine` is not here,
# because different values may mean the same hardware, see
# `pep508_evaluate.bzl`.
_VALUE_VARIABLES = [
    "implementation_name",
    "os_name",
    "platform_python_implementation",
    "platform_system",
    "sys_platform",
]

def _condition(*, intervals = {}, values = {}, opaque = (), text = None):
    """Create a condition, the markers that all need to hold.

    Args:
        intervals: {type}`dict[str, struct]` the interval of each version
            variable, a struct with the `lower` and the `upper` bounds, each
            is `None` or a struct with the `key` (the version sort key), the
            `text` (the version as written) and `inclusive` fields.
        values: {type}`dict[str, struct]` the values of each string
            variable, a struct with `allowed` ({type}`bool`) and `values`
            ({type}`tuple[str, ...]`, sorted), so that the variable either
            needs to be one of the values or none of them.
        opaque: {type}`tuple[str, ...]` the sorted markers that are not
            simplified.
        text: {type}`str | None` the marker to render, if the condition is
            from a single marker as written.

    Returns:
        {type}`struct` the condition, `_ALWAYS` if there are no markers.
    """
    terms = []
    for var, interval in intervals.items():
        lower = interval.lower
        upper = interval.upper
        if lower and upper and lower.inclusive and upper.inclusive and lower.key == upper.key:
            terms.append(_render_term(var, "==", lower.text))
            continue

        if lower:
            terms.append(_render_term(var, ">=" if lower.inclusive else ">", lower.text))
        if upper:
            terms.append(_render_term(var, "<=" if upper.inclusive else "<", upper.text))

    for var, value in values.items():
        op = "==" if value.allowed else "!="
        for v in value.values:
            terms.append(_render_term(var, op, v))

    terms.extend(opaque)
    return struct(
        intervals = intervals,
        values = values,
        opaque = opaque,
        # The simplified markers, sorted.
        terms = tuple(sorted(terms)),
        text = text,
    )

_ALWAYS = _condition()

def _render_term(var, op, value):
    if "\"" in value:
        return "{} {} '{}'".format(var, op, value)
    return "{} {} \"{}\"".format(var, op, value)

def _evaluate(req, extra):
    """Evaluate the marker of the requirement for an extra.

    Only the `extra` is known here, so the rest of the marker (e.g.
    `python_version >= "3.10"`) is returned unevaluated.

    Args:
        req: {type}`struct` the parsed requirement.
        extra: {type}`str` the extra to evaluate the marker for, the empty
            string is the package without extras.

    Returns:
        {type}`list[struct]` the conditions under which the marker holds,
        see `_condition`. `[]` means never and `[_ALWAYS]` means always.
    """
    if not req.marker:
        return [_ALWAYS]

    result = evaluate(req.marker, env = {"extra": extra}, strict = False)
    if result == True:
        return [_ALWAYS]
    if result == False:
        return []

    condition = _parse_condition(result)
    if condition == None:
        return []
    return [condition]

def _parse_condition(marker):
    """Parse a marker into a simplified condition.

    Args:
        marker: {type}`str` the marker.

    Returns:
        {type}`struct | None` the condition, see `_condition`, or `None` if
        the marker never holds.
    """
    opaque = _condition(opaque = (marker,), text = marker)

    # The serializer does not encode the escape sequences of the string
    # literals, so such markers are kept as they are written.
    for c in ["\\", "\n", "\r", "\000"]:
        if c in marker:
            return opaque

    tree = pypackaging.markers.parse(marker)
    for _ in range(len(marker)):
        if types.is_list(tree) and len(tree) == 1:
            tree = tree[0]
        else:
            break

    if types.is_tuple(tree):
        tree = [tree]

    condition = _ALWAYS
    for i, item in enumerate(tree):
        if i % 2:
            if item != "and":
                return opaque
            continue

        if types.is_list(item):
            when = _condition(opaque = (pypackaging.markers.to_string(item),))
        else:
            when = _item_condition(item)

        condition = _and(condition, when)
        if condition == None:
            return None

    return _condition(
        intervals = condition.intervals,
        values = condition.values,
        opaque = condition.opaque,
        text = marker,
    )

def _item_condition(item):
    """Create the condition of a single comparison.

    Args:
        item: {type}`tuple[struct, str, struct]` a parsed `(lhs, op, rhs)`
            comparison.

    Returns:
        {type}`struct` the condition.
    """
    lhs, op, rhs = item
    if lhs.type == "variable" and rhs.type == "string":
        var = lhs.value
        value = rhs.value
        if var in _VERSION_VARIABLES and op in _VERSION_OPERATORS and "*" not in value:
            version = pypackaging.version.try_parse(value)
            if version != None:
                bound = struct(key = version.key, text = value, inclusive = op in ["<=", "==", ">="])
                lower = None
                upper = None
                if op in [">", ">=", "=="]:
                    lower = bound
                if op in ["<", "<=", "=="]:
                    upper = bound
                return _condition(intervals = {var: struct(lower = lower, upper = upper)})

        if var in _VALUE_VARIABLES and op in ["==", "!="]:
            return _condition(values = {var: struct(allowed = op == "==", values = (value,))})

    return _condition(opaque = (pypackaging.markers.to_string([item]),))

def _and(condition, other):
    """AND two conditions.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`struct | None` the simplified condition of both, or `None` if
        the markers contradict each other.
    """
    if other == _ALWAYS:
        return condition
    if condition == _ALWAYS:
        return other

    intervals = dict(condition.intervals)
    for var, interval in other.intervals.items():
        if var in intervals:
            interval = _intersect_intervals(intervals[var], interval)
            if interval == None:
                return None
        intervals[var] = interval

    values = dict(condition.values)
    for var, value in other.values.items():
        if var in values:
            value = _intersect_values(values[var], value)
            if value == None:
                return None
        values[var] = value

    opaque = {m: None for m in condition.opaque}
    for m in other.opaque:
        opaque[m] = None

    return _condition(
        intervals = intervals,
        values = values,
        opaque = tuple(sorted(opaque)),
    )

def _intersect_intervals(interval, other):
    """Intersect two version intervals.

    Args:
        interval: {type}`struct` the interval, see `_condition`.
        other: {type}`struct` the other interval.

    Returns:
        {type}`struct | None` the intersection or `None` if it is empty.
    """
    lower = interval.lower
    if lower == None or (other.lower != None and _is_tighter(other.lower, lower, 1)):
        lower = other.lower

    upper = interval.upper
    if upper == None or (other.upper != None and _is_tighter(other.upper, upper, -1)):
        upper = other.upper

    if lower != None and upper != None:
        if lower.key > upper.key:
            return None
        if lower.key == upper.key and not (lower.inclusive and upper.inclusive):
            return None

    return struct(lower = lower, upper = upper)

def _is_tighter(bound, other, direction):
    """Check if a bound is tighter than another one.

    Args:
        bound: {type}`struct` the bound, see `_condition`.
        other: {type}`struct` the other bound of the same side.
        direction: {type}`int` `1` for the lower bounds and `-1` for the
            upper bounds.

    Returns:
        {type}`bool` `True` if the bound allows fewer versions.
    """
    if bound.key == other.key:
        return other.inclusive and not bound.inclusive
    if direction > 0:
        return bound.key > other.key
    return bound.key < other.key

def _intersect_values(value, other):
    """Intersect the values of a string variable.

    Args:
        value: {type}`struct` the values, see `_condition`.
        other: {type}`struct` the other values.

    Returns:
        {type}`struct | None` the intersection or `None` if no value is
        allowed.
    """
    if not value.allowed and not other.allowed:
        excluded = {v: None for v in value.values}
        for v in other.values:
            excluded[v] = None
        return struct(allowed = False, values = tuple(sorted(excluded)))

    if not value.allowed:
        value, other = other, value

    allowed = []
    for v in value.values:
        if (v in other.values) == other.allowed:
            allowed.append(v)

    if not allowed:
        return None
    return struct(allowed = True, values = tuple(allowed))

def _implies(condition, other):
    """Check if a condition implies another one.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`bool` `True` if `other` holds wherever `condition` holds.
    """
    for var, interval in other.intervals.items():
        if var not in condition.intervals:
            return False

        inner = condition.intervals[var]
        if interval.lower != None:
            if inner.lower == None or _is_tighter(interval.lower, inner.lower, 1):
                return False
        if interval.upper != None:
            if inner.upper == None or _is_tighter(interval.upper, inner.upper, -1):
                return False

    for var, value in other.values.items():
        if var not in condition.values:
            return False

        inner = condition.values[var]
        if not _implies_values(inner, value):
            return False

    for m in other.opaque:
        if m not in condition.opaque:
            return False

    return True

def _implies_values(value, other):
    """Check if the values of a string variable imply other values.

    Args:
        value: {type}`struct` the values, see `_condition`.
        other: {type}`struct` the other values.

    Returns:
        {type}`bool` `True` if every value that `value` allows is allowed by
        `other`.
    """
    if not value.allowed:
        if other.allowed:
            return False

        # Every value that `other` excludes needs to be excluded.
        for v in other.values:
            if v not in value.values:
                return False
        return True

    for v in value.values:
        if (v in other.values) != other.allowed:
            return False
    return True

def _add_condition(wanted, key, condition):
    """Add a condition under which a key is wanted.

    Args:
        wanted: {type}`dict[str, list[struct]]` the conditions of each key,
            it is modified in place.
        key: {type}`str` the key, e.g. an extra.
        condition: {type}`struct` the condition, see `_condition`.

    Returns:
        {type}`bool` `True` if the condition was added, `False` if one of
        the existing conditions of the key already covers it.
    """
    conditions = wanted.get(key, [])
    for existing in conditions:
        if _implies(condition, existing):
            return False

    kept = [c for c in conditions if not _implies(c, condition)]
    wanted[key] = kept + [condition]
    return True

def _render(condition):
    """Render a condition as a marker.

    Args:
        condition: {type}`struct` the condition, see `_condition`, it must
            not be `_ALWAYS`.

    Returns:
        {type}`str` the marker.
    """
    if condition.text != None:
        return condition.text
    if len(condition.terms) == 1:
        return condition.terms[0]
    return " and ".join(["({})".format(m) for m in condition.terms])

def _add_reqs(deps, deps_select, dep, reqs, *, extras):
    wanted = {}
    for req in reqs:
        for x, conditions in extras.items():
            for when in _evaluate(req, x):
                for condition in conditions:
                    combined = _and(condition, when)
                    if combined == None:
                        continue
                    if combined == _ALWAYS:
                        _add(deps, deps_select, dep)
                        return

                    _add_condition(wanted, dep, combined)

    markers = {}
    for condition in wanted.get(dep, []):
        markers[_render(condition)] = None

    if markers:
        _add(deps, deps_select, dep, sorted(markers))
