"""Generate a synthetic uv.lock file for the hub graph benchmarks.

The lock is written to the standard output. It has N packages with extras,
cycles between the extras of a package, cycles of three packages and packages
forked per platform, see README.md.
"""

import argparse
import random
import sys

_REGISTRY = 'source = { registry = "https://example.org/simple" }'
_HASH = "sha256:" + "1" * 64
_LINUX = "sys_platform == 'linux'"
_OTHER = "sys_platform != 'linux'"
_FORKS = (("1.0", _LINUX), ("2.0", _OTHER))


def _dep_lines(name, forked, extra, marker, fork, forks_list_both):
    """Return the dependency lines on a package, two for a forked package.

    Inside a fork, uv lists only the version of the same fork, unless
    `forks_list_both` is set.
    """
    ex = ', extra = ["{}"]'.format(extra) if extra else ""
    if name not in forked:
        mk = ', marker = "{}"'.format(marker) if marker else ""
        return ['{{ name = "{}"{}{} }}'.format(name, ex, mk)]

    if forks_list_both:
        fork = None
    lines = []
    for version, fork_marker in _FORKS:
        if fork and fork_marker != fork:
            continue
        if fork:
            m = marker
        elif marker:
            m = "{} and {}".format(marker, fork_marker)
        else:
            m = fork_marker
        mk = ', marker = "{}"'.format(m) if m else ""
        lines.append(
            '{{ name = "{}", version = "{}", {}{}{} }}'.format(
                name, version, _REGISTRY, ex, mk
            )
        )
    return lines


def generate(n, forks_list_both):
    """Return the text of a lock with `n` packages."""
    rnd = random.Random(42)
    names = ["p{:04d}".format(i) for i in range(n)]
    forked = set(names[5::10])
    with_extras = set(names[::3])
    deps = {}
    optional = {}
    for i, p in enumerate(names):
        later = names[i + 1 :]
        d = []
        for q in rnd.sample(later, min(3, len(later))):
            marker = "sys_platform == 'win32'" if rnd.random() < 0.2 else None
            d.append((q, None, marker))
        if i % 25 == 2:
            # A cycle of three packages.
            d.append((names[i - 2], None, None))
        if p in with_extras:
            d.append((p, "e0", None))
            tables = {}
            for e in ("e0", "e1", "e2"):
                tables[e] = []
                for q in rnd.sample(later, min(2, len(later))):
                    tables[e].append((q, None, None))
            # A cycle between the extras of the package.
            tables["e1"].append((p, "e2", None))
            tables["e2"].append((p, "e1", None))
            tables["all"] = [(p, "e1", None), (p, "e2", None)]
            optional[p] = tables
        deps[p] = d

    out = [
        "# A synthetic lock of the hub graph benchmarks, see gen_synth_lock.py.",
        "version = 1",
        "revision = 3",
        'requires-python = ">=3.12"',
        "resolution-markers = [",
        '    "{}",'.format(_LINUX),
        '    "{}",'.format(_OTHER),
        "]",
        "",
    ]

    def lines_of(edges, fork):
        lines = []
        for q, e, m in edges:
            lines.extend(_dep_lines(q, forked, e, m, fork, forks_list_both))
        return lines

    def package(p, version, fork):
        out.append("[[package]]")
        out.append('name = "{}"'.format(p))
        out.append('version = "{}"'.format(version))
        out.append(_REGISTRY)
        if fork:
            out.append('resolution-markers = ["{}"]'.format(fork))
        lines = lines_of(deps[p], fork)
        if lines:
            out.append("dependencies = [")
            for line in lines:
                out.append("    {},".format(line))
            out.append("]")
        out.append(
            'wheels = [{{ url = "https://example.org/{}-{}-py3-none-any.whl", hash = "{}" }}]'.format(
                p, version, _HASH
            )
        )
        out.append("")
        if p not in optional:
            return
        out.append("[package.optional-dependencies]")
        for e in sorted(optional[p]):
            out.append("{} = [".format(e))
            for line in lines_of(optional[p][e], fork):
                out.append("    {},".format(line))
            out.append("]")
        out.append("")

    for p in names:
        if p in forked:
            for version, fork in _FORKS:
                package(p, version, fork)
        else:
            package(p, "1.0", None)

    out.append("[[package]]")
    out.append('name = "root"')
    out.append('version = "0.0.0"')
    out.append('source = { virtual = "." }')
    out.append("dependencies = [")
    for p in names:
        e = "all" if p in with_extras else None
        for line in _dep_lines(p, forked, e, None, None, False):
            out.append("    {},".format(line))
    out.append("]")
    return "\n".join(out) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packages", type=int, help="the number of packages")
    parser.add_argument(
        "--forks-list-both",
        action="store_true",
        help=(
            "list the dependencies on both versions of a forked package in "
            "each fork, with contradictory markers, which uv does not do"
        ),
    )
    args = parser.parse_args()
    sys.stdout.write(generate(args.packages, args.forks_list_both))


if __name__ == "__main__":
    main()
