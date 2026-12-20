"""Print the metrics of the uv.lock hub benchmarks as markdown, see README.md.

Usage:

    report.py BASE.json [HEAD.json]

With one file, it prints a table of the metrics of each fixture. With two,
it prints the base, the head and their difference for each metric.
"""

import argparse
import json
import sys

# The metrics that are the same on each run with the same Bazel version, and
# their labels, in the order of the report.
EXACT = [
    ("extension_repos", "repos the extension creates"),
    ("repos_fetched_extension", "repos fetched by the extension"),
    ("hub_files", "hub files"),
    ("hub_bytes", "hub bytes"),
    ("hub_packages", "hub packages"),
    ("hub_targets", "hub targets"),
    ("hub_build_steps", "Starlark steps of the hub BUILD files"),
    ("hub_build_steps_max", "Starlark steps of the largest hub BUILD file"),
    ("repos_fetched_loading", "repos fetched by the loading"),
    ("repos_fetched_analysis", "repos fetched by the analysis"),
    ("analysis_targets", "analyzed targets"),
    ("analysis_packages_loaded", "packages loaded by the analysis"),
    ("analysis_targets_configured", "targets configured by the analysis"),
    ("configurations", "configurations"),
]

# The metrics that depend on the machine and its load.
NOISY = [
    ("extension_ms", "wall ms of the extension"),
    ("loading_ms", "wall ms of the loading"),
    ("analysis_ms", "wall ms of the analysis"),
    ("extension_peak_mb", "peak MB of the extension"),
    ("heap_after_extension_mb", "heap MB after the extension"),
    ("heap_after_loading_mb", "heap MB after the loading"),
    ("heap_after_analysis_mb", "heap MB after the analysis"),
]


def _format(key, value, sign=False):
    """Format a value, the floats in ms without and in MB with a decimal."""
    if value is None:
        return "-"
    if not isinstance(value, float):
        return "{:+d}".format(value) if sign and value else str(value)
    spec = ".0f" if key.endswith("_ms") else ".1f"
    return format(value, ("+" if sign and value else "") + spec)


def _delta(key, base, head):
    """Return the difference and the relative difference of two values."""
    if base is None or head is None:
        return "-", "-"
    delta = head - base
    text = _format(key, delta, sign=True)
    if not base:
        return text, "-"
    return text, "{:+.1f}%".format(100.0 * delta / base) if delta else "0.0%"


def _sections(metrics):
    """Return the exact and the noisy metrics, with the unknown ones exact."""
    known = set()
    for key, _ in EXACT + NOISY:
        known.add(key)
    unknown = []
    for key in sorted(metrics):
        if key not in known:
            unknown.append((key, key))
    return EXACT + unknown, NOISY


def _present(rows, results):
    """Return the rows that any of the results has."""
    present = []
    for key, label in rows:
        for metrics in results:
            if key in metrics:
                present.append((key, label))
                break
    return present


def _single_table(rows, metrics):
    lines = ["| metric | value |", "|---|---:|"]
    for key, label in rows:
        lines.append("| {} | {} |".format(label, _format(key, metrics.get(key))))
    return lines


def _diff_table(rows, base, head):
    lines = ["| metric | base | head | Δ | Δ% |", "|---|---:|---:|---:|---:|"]
    for key, label in rows:
        delta, relative = _delta(key, base.get(key), head.get(key))
        lines.append(
            "| {} | {} | {} | {} | {} |".format(
                label,
                _format(key, base.get(key)),
                _format(key, head.get(key)),
                delta,
                relative,
            )
        )
    return lines


def _fixture(name, results):
    lines = ["## " + name, ""]
    merged = {}
    for metrics in results:
        merged.update(metrics)
    exact, noisy = _sections(merged)
    exact = _present(exact, results)
    noisy = _present(noisy, results)

    if len(results) == 1:
        lines += _single_table(exact, results[0])
        if noisy:
            lines += ["", "### noisy", ""]
            lines += _single_table(noisy, results[0])
        return lines

    base, head = results
    unchanged = 0
    for key, _ in exact:
        if key in base and base.get(key) == head.get(key):
            unchanged += 1
    lines += ["exact: {}/{} metrics unchanged".format(unchanged, len(exact)), ""]
    lines += _diff_table(exact, base, head)
    if noisy:
        lines += ["", "### noisy", ""]
        lines += _diff_table(noisy, base, head)
    return lines


def render(results):
    """Render the metrics of one or two results as markdown."""
    names = []
    for result in results:
        for name in result["fixtures"]:
            if name not in names:
                names.append(name)

    versions = []
    for result in results:
        versions.append(str(result.get("bazel")))
    lines = ["# uv.lock hub benchmarks", "", "Bazel " + " → ".join(versions)]
    for name in sorted(names):
        fixture_results = []
        for result in results:
            fixture_results.append(result["fixtures"].get(name, {}))
        lines += [""] + _fixture(name, fixture_results)
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", help="the metrics JSON file")
    parser.add_argument("head", nargs="?", help="the metrics JSON file to compare")
    args = parser.parse_args(argv)

    results = []
    for path in [args.base, args.head]:
        if path:
            with open(path) as f:
                results.append(json.load(f))
    sys.stdout.write(render(results))


if __name__ == "__main__":
    main()
