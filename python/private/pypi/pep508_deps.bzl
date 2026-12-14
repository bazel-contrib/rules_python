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
load(":labels.bzl", "group_nodes")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")

# The maximum number of the conditions of an extra or a dependency, beyond
# which it is wanted unconditionally. Real packages have a few conditions,
# but the alternatives in different variables could give one per chain of
# the extras, which is exponential in the length of the chains.
_MAX_CONDITIONS = 64

# The variables that are compared as versions and are simplified to a single
# interval without some versions.
_VERSION_VARIABLES = [
    # keep-sorted start
    "implementation_version",
    "python_full_version",
    "python_version",
    # keep-sorted end
]

_VERSION_OPERATORS = [
    # keep-sorted start
    "!=",
    "<",
    "<=",
    "==",
    ">",
    ">=",
    # keep-sorted end
]

# The version variables whose values are always final releases, e.g. `3.13`,
# so that the strict bounds are folded with the excluded versions and the
# adjacent intervals. PEP 440 compares the strict bounds of the other
# variables differently, e.g. `<= "3.13.0"` and `!= "3.13.0"` hold for
# `python_full_version` `3.13.0rc1`, but `< "3.13.0"` does not.
_RELEASE_VARIABLES = [
    # keep-sorted start
    "python_version",
    # keep-sorted end
]

# LINT.IfChange(marker_escapes)
# The characters whose escape sequences `pypackaging.markers.to_string` does
# not re-encode; markers containing them are kept as they are written.
_MARKER_ESCAPE_CHARS = [
    # keep-sorted start
    "\000",
    "\\",
    "\n",
    "\r",
    # keep-sorted end
]
# LINT.ThenChange(//python/private/pypi/pep508_evaluate.bzl:marker_escapes)

_ALWAYS = struct(
    # dict[str, struct]: version variable name to its `_interval` struct.
    intervals = {},
    # tuple[str, ...]: sorted opaque marker clauses not simplified as intervals.
    opaque = (),
    # str | None: original marker text if unmodified, or None to render terms.
    text = None,
)

def parse_requires_dist(requires_dist):
    """Parse the `Requires-Dist` lines once, so that they can be reused.

    Args:
        requires_dist: {type}`list[str]` the list of RequiresDist lines from the
            METADATA file.

    Returns:
        {type}`list[struct]` the parsed and sorted requirements to pass as
        `reqs` to {obj}`deps`.
    """
    return sorted(
        [requirement(r) for r in requires_dist],
        key = lambda x: "{}:{}:{}".format(x.name, sorted(x.extras), x.marker),
    )

def deps_cache(include = []):
    """Create the cache for the {obj}`deps` calls for the targets of a package.

    A package with many extras has a target for each of them, so the same
    markers would be evaluated for each target.

    Args:
        include: {type}`list[str]` the packages to include, see {obj}`deps`.

    Returns:
        {type}`struct` the cache to pass as `cache` to {obj}`deps`.
    """
    return struct(
        # The normalized names of the packages to include.
        # {type}`dict[str, None]`
        include = {normalize_name(n): None for n in include},
        # The results of the markers keyed by the marker and the extra.
        # {type}`dict[tuple[str, str], bool | str]`
        markers = {},
    )

def deps(
        name,
        *,
        reqs,
        extras = [],
        excludes = [],
        include = [],
        keep_extras = False,
        available_extras = None,
        empty_extras = False,
        cache = None):
    """Get the dependencies from the RequiresDist of the wheel METADATA

    Args:
        name: {type}`str` the name of the wheel.
        reqs: {type}`list[struct]` the `Requires-Dist` lines of the METADATA
            file parsed by {obj}`parse_requires_dist`.
        excludes: {type}`list[str]` the packages to exclude, which are
            excluded with all of their extras. The extras and the markers
            of the values are ignored, e.g. `foo[bar]` excludes `foo`.
        include: {type}`list[str]` normalized base package names (without
            extras) to include, even when `keep_extras` is `True`. If empty,
            all deps from `requires_dist` are included.
        extras: {type}`list[str]` the requested extras to generate targets for.
        keep_extras: {type}`bool` keep the extras of the dependencies, if
            `True`, the dependencies with extras are returned as `foo[bar]`.
        available_extras: {type}`dict[str, list[str]] | None` the extras that
            are available for each package. A dependency on an extra that is
            not available is returned as a dependency on the package without
            that extra. All of the extras are available if it is `None`. Only
            used if `keep_extras` is set.
        empty_extras: {type}`bool` return the dependencies on the packages
            without extras as `foo[]`, so that the package without extras
            can be used for them instead of the package with all of the
            requested extras. These are the dependencies that are written
            without extras and, if `keep_extras` is set, the ones that have
            no available extras.
        cache: {type}`struct | None` the result of {obj}`deps_cache` to reuse
            across the calls with the same `reqs`. Its `include` is used
            instead of the `include` arg.

    Returns:
        A struct with attributes:
        * deps: {type}`list[str]` dependencies to include unconditionally.
        * deps_select: {type}`dict[str, str]` conditional dependencies mapped
          to their PEP 508 environment marker expression.
        * missing_extras: {type}`list[str]` dependencies on the extras that are
          not available, e.g. `foo[bar]`.
        * excluded_extras: {type}`list[str]` dependencies on the extras of the
          excluded packages, e.g. `foo[bar]`, if `keep_extras` is set.

        The dependencies are normalized names, e.g. `foo`, or normalized names
        with a single extra, e.g. `foo[bar]`, if the dependency is requested
        with extras and `keep_extras` is set. A dependency with multiple
        extras, e.g. `foo[bar,baz]`, is returned as `foo[bar]` and `foo[baz]`.
        A dependency on the package without extras is returned as `foo[]` if
        `empty_extras` is set.
    """
    if not reqs:
        return struct(
            deps = [],
            deps_select = {},
            missing_extras = [],
            excluded_extras = [],
        )

    deps = {}
    deps_select = {}
    name = normalize_name(name)
    if cache == None:
        cache = deps_cache(include)
    want_extras = _resolve_extras(name, reqs, extras, cache.markers)
    include = cache.include
    excludes = group_nodes(excludes)

    reqs_by_dep = {}
    missing_extras = {}
    excluded_extras = {}

    for req in reqs:
        # drop self edges
        if req.name_ == name:
            continue

        if include and req.name_ not in include:
            continue

        if req.name_ in excludes:
            # The packages are excluded with all of their extras. Only the
            # requirements that are used with the given extras are reported.
            if _is_used(req, want_extras, cache.markers):
                for e in req.extras if keep_extras else []:
                    excluded_extras["{}[{}]".format(req.name_, e)] = None
            continue

        dep_names = []
        missing = []
        available = None
        if available_extras != None and req.name_ in available_extras:
            # A `None` value is the format of the `packages` in the hub
            # `config.bzl` before the extras were recorded, so the extras of
            # the package are not known and none are available.
            available = available_extras[req.name_] or []
        for e in req.extras if keep_extras else []:
            dep = "{}[{}]".format(req.name_, e)
            if available == None or e in available:
                dep_names.append(dep)
            elif _is_used(req, want_extras, cache.markers):
                # Only the requirements that are used with the given extras
                # are missing something.
                missing.append(dep)

        # Without any extras that can be used, depend on the package itself.
        # If the extras of the requirement are not used at all, then it is
        # the package with all of the requested extras.
        if dep_names:
            pass
        elif empty_extras and (keep_extras or not req.extras):
            dep_names = [req.name_ + "[]"]
        else:
            dep_names = [req.name_]

        for dep in dep_names:
            reqs_by_dep.setdefault(dep, []).append(req)

        for dep in missing:
            missing_extras[dep] = None

    for dep, dep_reqs in reqs_by_dep.items():
        _add_reqs(
            deps,
            deps_select,
            dep,
            dep_reqs,
            extras = want_extras,
            results = cache.markers,
        )

    return struct(
        deps = sorted(deps),
        deps_select = {
            d: markers
            for d, markers in sorted(deps_select.items())
        },
        missing_extras = sorted(missing_extras),
        excluded_extras = sorted(excluded_extras),
    )

def _add(deps, deps_select, dep, markers = None):
    if not markers:
        deps[dep] = True
    elif len(markers) == 1:
        deps_select[dep] = markers[0]
    else:
        deps_select[dep] = "({})".format(") or (".join(sorted(markers)))

def _resolve_extras(self_name, reqs, extras, results):
    """Resolve extras which are due to depending on self[some_other_extra].

    Some packages may have cyclic dependencies resulting from extras being used,
    one example is `etils`, where we have one set of extras as aliases for other
    extras and we have an extra called 'all' that includes all other extras.

    Example: github.com/google/etils/blob/a0b71032095db14acf6b33516bca6d885fe09e35/pyproject.toml#L32.

    The requirement on the package itself may have more than the `extra` in
    its marker, e.g. `foo[b]; extra == "all" and python_version >= "3.10"`.
    The rest of such a marker is ANDed along the chain of the extras and
    with the markers of the requirements of the extra, so that the
    dependencies are selected only on the platforms where the marker holds.

    The conditions of each extra are computed with a fixed point. The
    version markers are simplified (see `_condition`), a chain whose version
    markers contradict each other is dropped and an extra keeps only the
    conditions that are not implied by another one of its conditions. Two
    conditions that differ in a single version variable are merged into
    one, e.g. `python_version != "3.10"` or `python_version != "3.11"` is
    always true, so that the number of the conditions stays small. The
    other markers, e.g. `sys_platform != "win32"`, are kept as they are
    written. The alternatives in them may still give a condition per
    chain, so an extra that gets more than `_MAX_CONDITIONS` conditions is
    wanted unconditionally, which selects more dependencies than needed but
    bounds the work.

    Args:
        self_name: {type}`str` the normalized name of the package.
        reqs: {type}`list[struct]` the parsed requirements.
        extras: {type}`list[str]` the requested extras.
        results: {type}`dict[tuple[str, str], bool | str]` the cache of the
            marker results, see {obj}`deps_cache`.

    Returns:
        {type}`dict[str, list[struct]]` the conditions under which each
        extra is wanted, see `_condition`. The empty string is the package
        without extras.
    """
    wanted = {}

    # The items are `(extra, condition)`, where the condition was added to
    # the extra in the previous round and is not propagated yet.
    todo = []
    for x in extras or [""]:
        normalized = normalize_name(x)
        conditions, added = _add_condition(
            wanted.get(normalized, []),
            _ALWAYS,
        )
        if added != None:
            wanted[normalized] = conditions
            todo.append((normalized, added))

    self_reqs = [
        req
        for req in reqs
        if req.name_ == self_name and req.extras
    ]
    if not self_reqs:
        return wanted

    # The number of the conditions added to each extra, including the ones
    # that were replaced by weaker or merged conditions later.
    num_added = {}

    # Every round adds a condition to an extra, and an extra gets at most
    # `_MAX_CONDITIONS` conditions before it is wanted unconditionally,
    # after which no condition is added to it, so the number of rounds is
    # bounded by the number of the extras times `_MAX_CONDITIONS + 2`.
    max_extras = len(todo)
    for req in self_reqs:
        max_extras += len(req.extras)

    for _ in range(max_extras * (_MAX_CONDITIONS + 2) + 1):
        if not todo:
            break

        next_todo = []
        for extra, condition in todo:
            if condition not in wanted[extra]:
                # A weaker condition has replaced it in the meantime.
                continue

            for req in self_reqs:
                when = _evaluate(req, extra, results)
                if when == None:
                    continue
                combined = _and(condition, when)
                if combined == None:
                    continue

                for x in req.extras:
                    conditions, added = _add_condition(
                        wanted.get(x, []),
                        combined,
                    )
                    if added == None:
                        continue

                    num_added[x] = num_added.get(x, 0) + 1
                    if num_added[x] > _MAX_CONDITIONS:
                        added = _ALWAYS
                        conditions = [_ALWAYS]
                    wanted[x] = conditions
                    next_todo.append((x, added))

        todo = next_todo

    return wanted

def _condition(*, intervals = {}, opaque = (), text = None):
    """Create a condition, the markers that all need to hold.

    Args:
        intervals: {type}`dict[str, struct]` the interval of each version
            variable, see `_interval`.
        opaque: {type}`tuple[str, ...]` the sorted markers that are not
            simplified, e.g. the comparisons of the string variables.
        text: {type}`str | None` the marker to render, if the condition is
            from a single marker as written.

    Returns:
        {type}`struct` the condition, `_ALWAYS` if there are no markers.
    """
    return struct(
        # dict[str, struct]: version variable name to its `_interval` struct.
        intervals = intervals,
        # tuple[str, ...]: sorted opaque marker clauses not simplified as
        # intervals.
        opaque = opaque,
        # str | None: original marker text if unmodified, or None to render
        # from `intervals` and `opaque`.
        text = text,
    )

def _bound(key, text, inclusive):
    """Create an endpoint bound of a version interval.

    Args:
        key: {type}`tuple` the PEP 440 version sort key.
        text: {type}`str` the version literal as written in the marker.
        inclusive: {type}`bool` whether the endpoint itself is allowed.

    Returns:
        {type}`struct` the version bound.
    """
    return struct(
        # tuple: PEP 440 version sort key.
        key = key,
        # str: version literal as written in the marker.
        text = text,
        # bool: whether the endpoint version itself is included.
        inclusive = inclusive,
    )

def _excluded_version(key, text):
    """Create an excluded version entry for a version interval.

    Args:
        key: {type}`tuple` the PEP 440 version sort key.
        text: {type}`str` the version literal as written in the marker.

    Returns:
        {type}`struct` the excluded version entry.
    """
    return struct(
        # tuple: PEP 440 version sort key.
        key = key,
        # str: version literal as written in the marker.
        text = text,
    )

def _interval(lower = None, upper = None, excluded = ()):
    """Create the interval of a version variable.

    Args:
        lower: {type}`struct | None` the lower bound, see `_bound`.
        upper: {type}`struct | None` the upper bound, see `_bound`.
        excluded: {type}`tuple[struct, ...]` the versions within the bounds
            that are not allowed, sorted by `key`, see `_excluded_version`.

    Returns:
        {type}`struct` the interval.
    """
    return struct(
        # struct | None: lower `_bound`, or None if unbounded below.
        lower = lower,
        # struct | None: upper `_bound`, or None if unbounded above.
        upper = upper,
        # tuple[struct, ...]: excluded `_excluded_version` entries within the
        # bounds, sorted by `key`.
        excluded = excluded,
    )

def _render_term(var, op, version):
    """Render a version comparison term as a PEP 508 marker expression.

    Args:
        var: {type}`str` the marker version variable name.
        op: {type}`str` the comparison operator.
        version: {type}`str` the version literal string.

    Returns:
        {type}`str` the formatted marker term.
    """
    return "{} {} \"{}\"".format(var, op, version)

def _evaluate(req, extra, results):
    """Evaluate the marker of the requirement for an extra.

    Only the `extra` is known here, so the rest of the marker (e.g.
    `python_version >= "3.10"`) is returned unevaluated.

    Args:
        req: {type}`struct` the parsed requirement.
        extra: {type}`str` the extra to evaluate the marker for, the empty
            string is the package without extras.
        results: {type}`dict[tuple[str, str], bool | str]` the cache of the
            marker results, see {obj}`deps_cache`.

    Returns:
        {type}`struct | None` the condition under which the marker holds, see
        `_condition`. `None` means never and `_ALWAYS` means always.
    """
    if not req.marker:
        return _ALWAYS

    key = (req.marker, extra)
    if key not in results:
        results[key] = evaluate(req.marker, env = {"extra": extra}, strict = False)
    result = results[key]
    if result == True:
        return _ALWAYS
    if result == False:
        return None

    return _parse_condition(result)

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
    for c in _MARKER_ESCAPE_CHARS:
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

    # A marker with a top-level `or` is not a conjunction, so it is kept as
    # it is written, even if one of its alternatives never holds.
    for i in range(1, len(tree), 2):
        if tree[i] != "and":
            return opaque

    condition = _ALWAYS
    for i, item in enumerate(tree):
        if i % 2:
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
    if lhs.type != "variable" or rhs.type != "string":
        return _condition(opaque = (pypackaging.markers.to_string([item]),))

    var = lhs.value
    value = rhs.value
    if (
        var not in _VERSION_VARIABLES or
        op not in _VERSION_OPERATORS or
        "*" in value
    ):
        return _condition(opaque = (pypackaging.markers.to_string([item]),))

    version = pypackaging.version.try_parse(value)
    if not _is_release(version):
        return _condition(opaque = (pypackaging.markers.to_string([item]),))

    if op == "!=":
        excluded = (_excluded_version(version.key, value),)
        return _condition(intervals = {var: _interval(excluded = excluded)})

    bound = _bound(version.key, value, op in ["<=", "==", ">="])
    lower = None
    upper = None
    if op in [">", ">=", "=="]:
        lower = bound
    if op in ["<", "<=", "=="]:
        upper = bound
    return _condition(intervals = {var: _interval(lower, upper)})

def _is_release(version):
    """Check if a version is a final release without an epoch or a local label.

    The comparisons with the other versions are kept as they are written,
    because PEP 440 compares them in ways that the intervals do not model,
    e.g. `< "3.13.0"` does not hold for `3.13.0rc1`, `== "3.13.0"` holds
    for `3.13.0+local` and `>= "3.10+local"` is compared as a string.

    Args:
        version: {type}`struct | None` the parsed version.

    Returns:
        {type}`bool` `True` if the version is a final release.
    """
    if version == None:
        return False
    return (
        version.epoch == 0 and
        version.pre == None and
        version.post == None and
        version.dev == None and
        version.local == None
    )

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
            interval = _intersect_intervals(
                intervals[var],
                interval,
                fold = var in _RELEASE_VARIABLES,
            )
            if interval == None:
                return None
        intervals[var] = interval

    opaque = {m: None for m in condition.opaque}
    for m in other.opaque:
        opaque[m] = None

    return _condition(
        intervals = intervals,
        opaque = tuple(sorted(opaque)),
    )

def _intersect_intervals(interval, other, *, fold):
    """Intersect two version intervals.

    Args:
        interval: {type}`struct` the interval, see `_interval`.
        other: {type}`struct` the other interval.
        fold: {type}`bool` whether the values are always final releases,
            see `_RELEASE_VARIABLES`.

    Returns:
        {type}`struct | None` the intersection or `None` if it is empty.
    """
    lower = interval.lower
    if lower == None:
        lower = other.lower
    elif other.lower != None:
        if _is_tighter(other.lower, lower, is_lower = True):
            lower = other.lower

    upper = interval.upper
    if upper == None:
        upper = other.upper
    elif other.upper != None:
        if _is_tighter(other.upper, upper, is_lower = False):
            upper = other.upper

    excluded = list(interval.excluded) + list(other.excluded)
    return _normalize_interval(lower, upper, excluded, fold = fold)

def _normalize_interval(lower, upper, excluded, *, fold):
    """Create an interval with only the excluded versions within the bounds.

    Args:
        lower: {type}`struct | None` the lower bound, see `_interval`.
        upper: {type}`struct | None` the upper bound.
        excluded: {type}`list[struct]` the excluded versions, in any order
            and possibly outside of the bounds.
        fold: {type}`bool` whether to fold the excluded versions into the
            inclusive bounds, see `_RELEASE_VARIABLES`.

    Returns:
        {type}`struct | None` the interval or `None` if it is empty.
    """
    if fold:
        for entry in excluded:
            if lower != None and lower.inclusive and entry.key == lower.key:
                lower = _bound(lower.key, lower.text, False)
            if upper != None and upper.inclusive and entry.key == upper.key:
                upper = _bound(upper.key, upper.text, False)

    if lower != None and upper != None:
        if lower.key > upper.key:
            return None
        if lower.key == upper.key and not (lower.inclusive and upper.inclusive):
            return None

    bounds = _interval(lower, upper)
    kept = []
    for entry in sorted(excluded, key = lambda b: b.key):
        if kept and kept[-1].key == entry.key:
            continue
        if _contains(bounds, entry.key):
            kept.append(entry)

    if kept and lower != None and upper != None and lower.key == upper.key:
        # The only allowed version is excluded.
        return None

    return _interval(lower, upper, tuple(kept))

def _contains(interval, key):
    """Check if an interval contains a version.

    Args:
        interval: {type}`struct` the interval, see `_interval`.
        key: {type}`tuple` the version sort key.

    Returns:
        {type}`bool` `True` if the version is allowed.
    """
    lower = interval.lower
    if lower != None:
        if key < lower.key:
            return False
        if key == lower.key and not lower.inclusive:
            return False

    upper = interval.upper
    if upper != None:
        if key > upper.key:
            return False
        if key == upper.key and not upper.inclusive:
            return False

    for entry in interval.excluded:
        if entry.key == key:
            return False
    return True

def _union_intervals(interval, other, *, fold):
    """Unite two version intervals.

    Args:
        interval: {type}`struct` the interval, see `_interval`.
        other: {type}`struct` the other interval.
        fold: {type}`bool` whether to unite the intervals that meet at a
            strict bound, see `_RELEASE_VARIABLES`.

    Returns:
        {type}`struct | None` the union or `None` if it is not a single
        interval, e.g. `< 3.9` or `> 3.10`.
    """
    other_starts_first = other.lower == None
    if not other_starts_first and interval.lower != None:
        other_starts_first = _is_tighter(
            interval.lower,
            other.lower,
            is_lower = True,
        )
    if other_starts_first:
        interval, other = other, interval

    # Now `interval` starts first.
    excluded = list(interval.excluded) + list(other.excluded)
    first_upper = interval.upper
    if first_upper != None and other.lower != None:
        if first_upper.key < other.lower.key:
            return None
        if first_upper.key == other.lower.key:
            both_inclusive = first_upper.inclusive and other.lower.inclusive
            if not both_inclusive:
                if not fold:
                    return None
                if not first_upper.inclusive and not other.lower.inclusive:
                    # The intervals meet at a version that neither allows.
                    excluded.append(
                        _excluded_version(first_upper.key, first_upper.text),
                    )

    upper = first_upper
    if upper != None:
        if other.upper == None:
            upper = None
        elif _is_tighter(upper, other.upper, is_lower = False):
            upper = other.upper

    kept = []
    for entry in excluded:
        in_interval = _contains(interval, entry.key)
        in_other = _contains(other, entry.key)
        if not in_interval and not in_other:
            kept.append(entry)

    return _normalize_interval(interval.lower, upper, kept, fold = fold)

def _is_tighter(bound, other, *, is_lower):
    """Check if a bound is tighter than another one.

    Args:
        bound: {type}`struct` the bound, see `_bound`.
        other: {type}`struct` the other bound of the same side.
        is_lower: {type}`bool` `True` for lower bounds, `False` for upper
            bounds.

    Returns:
        {type}`bool` `True` if the bound allows fewer versions.
    """
    if bound.key == other.key:
        return other.inclusive and not bound.inclusive
    if is_lower:
        return bound.key > other.key
    return bound.key < other.key

def _bounds_equal(bound, other):
    """Check if two optional bounds are semantically equal.

    Args:
        bound: {type}`struct | None` the bound, see `_bound`.
        other: {type}`struct | None` the other bound.

    Returns:
        {type}`bool` `True` if both bounds represent the same endpoint.
    """
    if bound == None or other == None:
        return bound == other
    return bound.key == other.key and bound.inclusive == other.inclusive

def _intervals_equal(interval, other):
    """Check if two intervals are semantically equal.

    Args:
        interval: {type}`struct` the interval, see `_interval`.
        other: {type}`struct` the other interval.

    Returns:
        {type}`bool` `True` if both intervals allow the same versions.
    """
    if not _bounds_equal(interval.lower, other.lower):
        return False
    if not _bounds_equal(interval.upper, other.upper):
        return False
    if len(interval.excluded) != len(other.excluded):
        return False
    for i in range(len(interval.excluded)):
        if interval.excluded[i].key != other.excluded[i].key:
            return False
    return True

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
            if inner.lower == None:
                return False
            if _is_tighter(interval.lower, inner.lower, is_lower = True):
                return False
        if interval.upper != None:
            if inner.upper == None:
                return False
            if _is_tighter(interval.upper, inner.upper, is_lower = False):
                return False
        for entry in interval.excluded:
            if _contains(inner, entry.key):
                return False

    for m in other.opaque:
        if m not in condition.opaque:
            return False

    return True

def _merge(condition, other):
    """Merge two conditions that differ in a single version variable into one.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`struct | None` the condition under which either of them
        holds, or `None` if it is not a single condition.
    """
    if condition.opaque != other.opaque:
        return None
    if sorted(condition.intervals) != sorted(other.intervals):
        return None

    intervals = dict(condition.intervals)
    differing = 0
    for var, interval in other.intervals.items():
        if _intervals_equal(intervals[var], interval):
            continue
        differing += 1
        if differing > 1:
            return None
        union = _union_intervals(
            intervals[var],
            interval,
            fold = var in _RELEASE_VARIABLES,
        )
        if union == None:
            return None
        if union == _interval():
            intervals.pop(var)
        else:
            intervals[var] = union

    if differing != 1:
        return None

    return _condition(
        intervals = intervals,
        opaque = condition.opaque,
    )

def _add_condition(conditions, condition, *, merge = True):
    """Add a condition to a list of disjunctive conditions.

    Args:
        conditions: {type}`list[struct]` the existing conditions, see
            `_condition`.
        condition: {type}`struct` the condition to add, see `_condition`.
        merge: {type}`bool` whether to merge the condition with the existing
            ones, see `_merge`. The markers of the dependencies are kept as
            they are written.

    Returns:
        {type}`tuple[list[struct], struct | None]` the updated condition list
        and the condition that was added (which may be weaker than `condition`
        if merged, `_ALWAYS` if there would be more than `_MAX_CONDITIONS`
        conditions, or `None` if an existing condition already covers it).
    """
    for existing in conditions:
        if _implies(condition, existing):
            return conditions, None

    if merge:
        # Each merge removes one of the conditions.
        for _ in range(len(conditions)):
            if condition == _ALWAYS:
                break
            merged = None
            for existing in conditions:
                merged = _merge(existing, condition)
                if merged != None:
                    conditions = [c for c in conditions if c != existing]
                    condition = merged
                    break
            if merged == None:
                break

    kept = [c for c in conditions if not _implies(c, condition)]
    if len(kept) >= _MAX_CONDITIONS:
        return [_ALWAYS], _ALWAYS

    return kept + [condition], condition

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

    terms = []
    for var, interval in condition.intervals.items():
        lower = interval.lower
        upper = interval.upper
        is_exact = (
            lower != None and
            upper != None and
            lower.inclusive and
            upper.inclusive and
            lower.key == upper.key
        )
        if is_exact:
            terms.append(_render_term(var, "==", lower.text))
            continue

        if lower != None:
            lower_op = ">=" if lower.inclusive else ">"
            terms.append(_render_term(var, lower_op, lower.text))
        if upper != None:
            upper_op = "<=" if upper.inclusive else "<"
            terms.append(_render_term(var, upper_op, upper.text))
        for entry in interval.excluded:
            terms.append(_render_term(var, "!=", entry.text))

    terms.extend(condition.opaque)
    terms = sorted(terms)
    if len(terms) == 1:
        return terms[0]
    return " and ".join(["({})".format(m) for m in terms])

def _is_used(req, extras, results):
    """Check if the requirement is used with any of the wanted extras.

    Args:
        req: {type}`struct` the parsed requirement.
        extras: {type}`dict[str, list[struct]]` the conditions under which
            each extra is wanted, see `_resolve_extras`.
        results: {type}`dict[tuple[str, str], bool | str]` the cache of the
            marker results, see {obj}`deps_cache`.

    Returns:
        {type}`bool` whether the marker of the requirement can hold on any
        platform for any of the wanted extras.
    """
    for x, conditions in extras.items():
        when = _evaluate(req, x, results)
        if when == None:
            continue
        for condition in conditions:
            if _and(condition, when) != None:
                return True

    return False

def _add_reqs(deps, deps_select, dep, reqs, *, extras, results):
    """Add a dependency's requirements to `deps` or `deps_select`.

    Args:
        deps: {type}`dict[str, bool]` unconditional dependencies (mutated).
        deps_select: {type}`dict[str, str]` conditional dependencies mapped to
            their marker expression (mutated).
        dep: {type}`str` the normalized dependency name.
        reqs: {type}`list[struct]` requirements targeting `dep`.
        extras: {type}`dict[str, list[struct]]` resolved extras and their
            conditions from `_resolve_extras`.
        results: {type}`dict[tuple[str, str], bool | str]` the cache of the
            marker results, see {obj}`deps_cache`.
    """
    for req in reqs:
        if not req.marker:
            _add(deps, deps_select, dep)
            return

    dep_conditions = []
    for req in reqs:
        for x, conditions in extras.items():
            when = _evaluate(req, x, results)
            if when == None:
                continue
            for condition in conditions:
                combined = _and(condition, when)
                if combined == None:
                    continue
                if combined == _ALWAYS:
                    _add(deps, deps_select, dep)
                    return

                dep_conditions, added = _add_condition(
                    dep_conditions,
                    combined,
                    merge = False,
                )
                if added == _ALWAYS:
                    _add(deps, deps_select, dep)
                    return

    markers = {}
    for condition in dep_conditions:
        markers[_render(condition)] = None

    if markers:
        _add(deps, deps_select, dep, sorted(markers))
