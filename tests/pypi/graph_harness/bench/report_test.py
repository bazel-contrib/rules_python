import json

import pytest

from tests.pypi.graph_harness.bench import report


@pytest.fixture(name="base")
def fixture_base():
    return {
        "version": 1,
        "bazel": "9.1.1",
        "fixtures": {
            "dev": {
                "extension_repos": 46,
                "hub_targets": 529,
                "hub_build_steps": 1000,
                "analysis_ms": 400.0,
                "extension_peak_mb": 300.4,
            },
        },
    }


@pytest.fixture(name="head")
def fixture_head(base):
    head = json.loads(json.dumps(base))
    dev = head["fixtures"]["dev"]
    dev["hub_build_steps"] = 900
    dev["analysis_ms"] = 500.0
    return head


def test_single_report_has_a_table_per_fixture(base):
    got = report.render([base])

    assert "## dev" in got
    assert "| repos the extension creates | 46 |" in got
    assert "| Starlark steps of the hub BUILD files | 1000 |" in got


def test_single_report_puts_noisy_metrics_last(base):
    got = report.render([base])

    noisy = got.index("noisy")
    assert got.index("Starlark steps") < noisy
    assert got.index("wall ms of the analysis") > noisy
    assert "| peak MB of the extension | 300.4 |" in got


def test_two_reports_show_the_deltas(base, head):
    got = report.render([base, head])

    assert "| metric | base | head | Δ | Δ% |" in got
    assert (
        "| Starlark steps of the hub BUILD files | 1000 | 900 | -100 | -10.0% |" in got
    )
    assert "| repos the extension creates | 46 | 46 | 0 | 0.0% |" in got
    assert "| wall ms of the analysis | 400 | 500 | +100 | +25.0% |" in got


def test_two_reports_count_the_unchanged_exact_metrics(base, head):
    got = report.render([base, head])

    # The noisy metrics are not counted.
    assert "exact: 2/3 metrics unchanged" in got


def test_missing_values_and_zero_base(base, head):
    base["fixtures"]["dev"]["hub_targets"] = 0
    del head["fixtures"]["dev"]["extension_repos"]

    got = report.render([base, head])

    assert "| hub targets | 0 | 529 | +529 | - |" in got
    assert "| repos the extension creates | 46 | - | - | - |" in got


def test_fixture_only_in_head(base, head):
    head["fixtures"]["synth"] = {"hub_targets": 3}

    got = report.render([base, head])

    assert "## synth" in got
    assert "| hub targets | - | 3 | - | - |" in got


def test_unknown_metrics_are_shown(base):
    base["fixtures"]["dev"]["new_metric"] = 7

    got = report.render([base])

    assert "| new_metric | 7 |" in got


def test_main_reads_the_files(tmp_path, base, capsys):
    path = tmp_path / "base.json"
    path.write_text(json.dumps(base))

    report.main([str(path)])

    assert "## dev" in capsys.readouterr().out
