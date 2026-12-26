import json
import os
import zipfile

import pytest

from python.runfiles import runfiles
from tests.pypi.graph_harness.bench import gen_wheels

_LOCK = """\
version = 1

[[package]]
name = "foo-bar"
version = "1.0"
source = { registry = "https://example.org/simple" }
dependencies = [
    { name = "baz", marker = "sys_platform == 'linux'" },
]
sdist = { url = "https://example.org/foo_bar-1.0.tar.gz" }
wheels = [
    { url = "https://example.org/foo_bar-1.0-cp312-cp312-linux_x86_64.whl" },
]

[package.optional-dependencies]
fast = [
    { name = "qux", extra = ["a", "b"], marker = "python_version < '3.12'" },
    { name = "baz" },
]

[[package]]
name = "baz"
version = "1.0"
source = { git = "https://example.org/baz?rev=main#0123" }

[[package]]
name = "baz"
version = "2.0"
source = { git = "https://example.org/baz?rev=next#4567" }

[[package]]
name = "From.URL"
version = "4.0"
source = { url = "https://example.org/from_url.tar.gz#sha256=abc" }
sdist = { hash = "sha256:abc" }

[[package]]
name = "local"
version = "3.0"
source = { path = "dist" }
wheels = [
    { path = "dist/local-3.0-py3-none-any.whl" },
    { filename = "local-3.0-cp312-none-any.whl" },
]

[[package]]
name = "root"
source = { virtual = "." }
"""


@pytest.fixture(name="lock")
def fixture_lock(tmp_path):
    path = tmp_path / "uv.lock"
    path.write_text(_LOCK)
    return path


@pytest.fixture(name="zipper")
def fixture_zipper():
    rf = runfiles.CreateOrRaise()
    return rf.Rlocation(os.environ["ZIPPER"])


def test_metadata():
    pkg = gen_wheels.load_lock(_LOCK)["package"][0]

    assert gen_wheels.metadata(pkg) == "\n".join(
        [
            "Metadata-Version: 2.1",
            "Name: foo-bar",
            "Version: 1.0",
            "Requires-Dist: baz ; sys_platform == 'linux'",
            "Provides-Extra: fast",
            "Requires-Dist: qux[a,b] ; (python_version < '3.12') and "
            + 'extra == "fast"',
            'Requires-Dist: baz ; extra == "fast"',
            "",
        ]
    )


def test_wheel_filenames():
    lock = gen_wheels.load_lock(_LOCK)

    got = {}
    for filename, pkg in gen_wheels.lock_wheels(lock).items():
        got[filename] = (pkg["name"], pkg.get("version"))

    assert got == {
        # The wheel of the uv.lock file and the dummy of its sdist.
        "foo_bar-1.0-cp312-cp312-linux_x86_64.whl": ("foo-bar", "1.0"),
        "foo_bar-1.0-py3-none-any.whl": ("foo-bar", "1.0"),
        # A dummy per version of the packages without wheels.
        "baz-1.0-py3-none-any.whl": ("baz", "1.0"),
        "baz-2.0-py3-none-any.whl": ("baz", "2.0"),
        "from_url-4.0-py3-none-any.whl": ("From.URL", "4.0"),
        # The wheels without a `url` are keyed by `path`, else `filename`.
        "local-3.0-py3-none-any.whl": ("local", "3.0"),
        "local-3.0-cp312-none-any.whl": ("local", "3.0"),
        # A package without a version gets the version `0`.
        "root-0-py3-none-any.whl": ("root", None),
    }


def test_direct_references():
    lock = gen_wheels.load_lock(_LOCK)

    # The URL of the `<name> @ <url>` requirement line of `whl_library`,
    # without the fragment, see extension.bzl.
    assert gen_wheels.direct_references(lock) == {
        "baz @ git+https://example.org/baz@0123": "baz-1.0-py3-none-any.whl",
        "baz @ git+https://example.org/baz@4567": "baz-2.0-py3-none-any.whl",
        "from-url @ https://example.org/from_url.tar.gz": (
            "from_url-4.0-py3-none-any.whl"
        ),
    }


def test_main_writes_the_wheels(lock, zipper, tmp_path):
    out = tmp_path / "out"

    gen_wheels.main(["--uv-lock", str(lock), "--zipper", zipper, "--out", str(out)])

    assert sorted(os.listdir(out)) == [
        "baz-1.0-py3-none-any.whl",
        "baz-2.0-py3-none-any.whl",
        "direct_references.json",
        "foo_bar-1.0-cp312-cp312-linux_x86_64.whl",
        "foo_bar-1.0-py3-none-any.whl",
        "from_url-4.0-py3-none-any.whl",
        "local-3.0-cp312-none-any.whl",
        "local-3.0-py3-none-any.whl",
        "root-0-py3-none-any.whl",
    ]
    assert json.loads((out / "direct_references.json").read_text()) == (
        gen_wheels.direct_references(gen_wheels.load_lock(_LOCK))
    )
    with zipfile.ZipFile(out / "baz-2.0-py3-none-any.whl") as whl:
        assert whl.namelist() == [
            "baz-2.0.dist-info/METADATA",
            "baz-2.0.dist-info/WHEEL",
            "baz/__init__.py",
            "baz-2.0.dist-info/RECORD",
        ]
        # Wheels use `\n` line endings on every host, also on Windows.
        for name in whl.namelist():
            assert b"\r" not in whl.read(name), name
        assert "Version: 2.0\n" in whl.read("baz-2.0.dist-info/METADATA").decode()
        assert whl.read("baz-2.0.dist-info/RECORD").decode() == "\n".join(
            [
                "baz-2.0.dist-info/METADATA,,",
                "baz-2.0.dist-info/WHEEL,,",
                "baz/__init__.py,,",
                "baz-2.0.dist-info/RECORD,,",
                "",
            ]
        )


def test_main_is_deterministic(lock, zipper, tmp_path):
    outs = []
    for name, umask in (("a", 0o022), ("b", 0o077)):
        out = tmp_path / name
        old = os.umask(umask)
        try:
            gen_wheels.main(
                ["--uv-lock", str(lock), "--zipper", zipper, "--out", str(out)]
            )
        finally:
            os.umask(old)
        outs.append(out)

    for filename in os.listdir(outs[0]):
        first = (outs[0] / filename).read_bytes()
        assert (outs[1] / filename).read_bytes() == first, filename


def test_dummy_filename_is_the_name_of_the_extension():
    # The `name_` of `requirement` in pep508_requirement.bzl.
    pkg = {"name": "Zope.Interface", "version": "1.0"}

    assert gen_wheels.dummy_filename(pkg) == "zope_interface-1.0-py3-none-any.whl"
