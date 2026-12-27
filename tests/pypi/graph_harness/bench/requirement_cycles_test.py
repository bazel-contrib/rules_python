from tests.pypi.graph_harness.bench import requirement_cycles

_REGISTRY = 'source = { registry = "https://example.org/simple" }'


def _package(name, deps="", extras="", source=_REGISTRY):
    lines = ["[[package]]", 'name = "{}"'.format(name), source]
    lines.append("dependencies = [{}]".format(deps))
    if extras:
        lines += ["[package.optional-dependencies]", extras]
    return "\n".join(lines) + "\n"


def _root(deps):
    return _package("root", deps, source='source = { virtual = "." }')


def test_no_cycles():
    lock = _root('{ name = "a" }') + _package("a", '{ name = "b" }') + _package("b")

    assert requirement_cycles.find_cycles(lock) == []


def test_cycles_that_share_a_package_are_one():
    lock = (
        _root('{ name = "a" }')
        + _package("a", '{ name = "c" }, { name = "b" }')
        + _package("b", '{ name = "a" }')
        + _package("c", '{ name = "a" }')
    )

    assert requirement_cycles.find_cycles(lock) == [["a", "b", "c"]]


def test_cycle_through_an_extra():
    """The hub uses all extras of the lock file, also if nothing requests them."""
    packages = _package("a", extras='x = [{ name = "b" }]') + _package(
        "b", '{ name = "a" }'
    )

    with_extra = _root('{ name = "a", extra = ["x"] }') + packages
    without_extra = _root('{ name = "a" }, { name = "b" }') + packages
    without_root = packages

    assert requirement_cycles.find_cycles(with_extra) == [["a", "b"]]
    assert requirement_cycles.find_cycles(without_extra) == [["a", "b"]]
    assert requirement_cycles.find_cycles(without_root) == [["a", "b"]]


def test_cycle_with_a_marker():
    lock = (
        _root('{ name = "a" }')
        + _package("a", '{ name = "b", marker = "sys_platform == \'linux\'" }')
        + _package("b", '{ name = "a" }')
    )

    assert requirement_cycles.find_cycles(lock) == [["a", "b"]]


def test_cycles_of_extras_and_of_the_workspace_are_ignored():
    lock = _root('{ name = "a", extra = ["x"] }') + _package(
        "a",
        '{ name = "root" }',
        'x = [{ name = "a", extra = ["y"] }]\ny = [{ name = "a", extra = ["x"] }]',
    )

    assert requirement_cycles.find_cycles(lock) == []
