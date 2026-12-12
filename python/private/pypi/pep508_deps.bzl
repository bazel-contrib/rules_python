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
load(":labels.bzl", "group_nodes")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")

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
        include: {type}`list[str]` what packages should we exclude. If it is not
            specified, then we will include all deps from `requires_dist`.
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
        * deps_select: {type}`dict[str, list[str]]` dependencies to include on particular
              subset of target platforms.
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
            if not req.marker or _evaluate_any(req, want_extras, cache.markers):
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
            elif not req.marker or _evaluate_any(req, want_extras, cache.markers):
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

    Some packages may have cyclic dependencies resulting from extras being used, one example is
    `etils`, where we have one set of extras as aliases for other extras
    and we have an extra called 'all' that includes all other extras.

    Example: github.com/google/etils/blob/a0b71032095db14acf6b33516bca6d885fe09e35/pyproject.toml#L32.

    When the `requirements.txt` is generated by `pip-tools`, then it is likely that
    this step is not needed, but for other `requirements.txt` files this may be useful.

    NOTE @aignas 2023-12-08: the extra resolution is not platform dependent,
    but in order for it to become platform dependent we would have to have
    separate targets for each extra in extras.
    """

    # Resolve any extra extras due to self-edges, empty string means no
    # extras The empty string in the set is just a way to make the handling
    # of no extras and a single extra easier and having a set of {"", "foo"}
    # is equivalent to having {"foo"}.
    #
    # Use a dict as a set here to simplify operations.
    extras = {x: None for x in (extras or [""])}

    self_reqs = []
    for req in reqs:
        if req.name_ != self_name:
            continue

        if req.marker == None:
            # I am pretty sure we cannot reach this code as it does not
            # make sense to specify packages in this way, but since it is
            # easy to handle, lets do it.
            #
            # TODO @aignas 2023-12-08: add a test
            extras = extras | {x: None for x in req.extras}
        else:
            # process these in a separate loop
            self_reqs.append(req)

    for _ in range(10000):
        # handles packages with up to 10000 recursive extras
        new_extras = {}
        for req in self_reqs:
            if _evaluate_any(req, extras, results):
                new_extras.update({x: None for x in req.extras})
            else:
                continue

        num_extras_before = len(extras)
        extras = extras | new_extras

        # We have reached a fixed point once merging in the newly discovered
        # extras stops growing the set. Comparing against len(new_extras) here
        # compares the number of extras found in this round against the total
        # known before it, which are unrelated quantities: it stops early when
        # the two happen to be equal, dropping extras that are only reachable
        # through another round, and never triggers at all for the common case
        # of a package with no self-referencing extras.
        if num_extras_before == len(extras):
            break

    # Poor mans set
    return sorted(extras)

def _evaluate(results, marker, extra):
    """Evaluate the marker for the extra, reusing the results.

    Only the `extra` is known here, so the rest of the marker (e.g.
    `python_version >= "3.10"`) is left unevaluated.
    """
    key = (marker, extra)
    if key not in results:
        results[key] = evaluate(marker, env = {"extra": extra}, strict = False)
    return results[key]

def _evaluate_any(req, extras, results):
    for extra in extras:
        # The extras are not resolved per platform, so a requirement with a
        # marker that is not fully evaluated counts as needed.
        if _evaluate(results, req.marker, extra) != False:
            return True

    return False

def _add_reqs(deps, deps_select, dep, reqs, *, extras, results):
    for req in reqs:
        if not req.marker:
            _add(deps, deps_select, dep)
            return

    markers = {}
    found_unconditional = False
    for req in reqs:
        for x in extras:
            m = _evaluate(results, req.marker, x)
            if m == False:
                continue
            elif m == True:
                _add(deps, deps_select, dep)
                found_unconditional = True
                break
            else:
                markers[m] = None
                continue
        if found_unconditional:
            break

    if markers and not found_unconditional:
        _add(deps, deps_select, dep, sorted(markers))
