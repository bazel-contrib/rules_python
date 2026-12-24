# Copyright 2025 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
"""Tests for parsing the requirement specifier."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:pep508_requirement.bzl",
    "requirement",
    "strip_extras",
    "to_pep508",
)  # buildifier: disable=bzl-visibility

_tests = []

def _test_requirement_line_parsing(env):
    want = {
        " name1[ foo ] ": ("name1", ["foo"], ""),
        "Name[foo]": ("name", ["foo"], ""),
        # The `;` of the URL parameters is not the start of the marker
        "foo @ https://example.org/a;param/foo-1.0-py3-none-any.whl": (
            "foo",
            [],
            "",
        ),
        "foo @ https://example.org/a;param/foo-1.0-py3-none-any.whl ; os_name == 'a'": (
            "foo",
            [],
            "os_name == 'a'",
        ),
        "foo @ https://example.org/a;param/foo-1.0-py3-none-any.whl;os_name=='a'": (
            "foo",
            [],
            "os_name=='a'",
        ),
        # Unsupported dotted aliases in URLs do not start a marker
        "foo @ https://example.org/a;platform.system=='Linux'": (
            "foo",
            [],
            "",
        ),
        "foo @ https://example.org/foo-1.0-py3-none-any.whl ; platform_release == 'a;b'": (
            "foo",
            [],
            "platform_release == 'a;b'",
        ),
        "foo @ https://example.org/foo-1.0-py3-none-any.whl ; platform_release == 'user@host -v' --hash=sha256:deadbeef": (
            "foo",
            [],
            "platform_release == 'user@host -v'",
        ),
        # No whitespace between the URL and the marker
        "foo @ https://example.org/foo-1.0-py3-none-any.whl; os_name == 'a'": ("foo", [], "os_name == 'a'"),
        "foo @ https://example.org/foo-1.0-py3-none-any.whl;os_name==sys_platform": (
            "foo",
            [],
            "os_name==sys_platform",
        ),
        "foo @ https://example.org/foo-1.0-py3-none-any.whl;platform_release == 'user@host -v' --hash=sha256:deadbeef": (
            "foo",
            [],
            "platform_release == 'user@host -v'",
        ),
        "foo @ https://example.org/foo-1.0-py3-none-any.whl;python_version not in '2.7' and (os_name == 'a' or extra == 'b')": (
            "foo",
            [],
            "python_version not in '2.7' and (os_name == 'a' or extra == 'b')",
        ),
        # The dotted aliases that `packaging` accepts start a marker
        "foo @ https://example.org/foo-1.0-py3-none-any.whl;sys.platform=='a'": (
            "foo",
            [],
            "sys.platform=='a'",
        ),
        "foo @ https://example.org/o'clock/foo-1.0-py3-none-any.whl --hash=sha256:deadbeef": (
            "foo",
            [],
            "",
        ),
        "foo @ https://example.org/o'clock/foo-1.0-py3-none-any.whl ; platform_release == 'custom -- kernel' --hash=sha256:deadbeef": (
            "foo",
            [],
            "platform_release == 'custom -- kernel'",
        ),
        "foo @ https://example.org/o'clock/foo-1.0-py3-none-any.whl;extra==\"url\"": (
            "foo",
            [],
            "extra==\"url\"",
        ),
        "foo @ https://example.org/o'clock/foo-1.0-py3-none-any.whl;extra==\"url\" --hash=sha256:deadbeef": (
            "foo",
            [],
            "extra==\"url\"",
        ),
        "name [fred,bar] @ http://foo.com ; python_version=='2.7'": ("name", ["bar", "fred"], "python_version=='2.7'"),
        "name; (os_name=='a' or os_name=='b') and os_name=='c'": ("name", [], "(os_name=='a' or os_name=='b') and os_name=='c'"),
        "name@http://foo.com": ("name", [], ""),
        "name[ Foo123 ]": ("name", ["foo123"], ""),
        "name[extra-one,extra-two.three]==1.0": ("name", ["extra_one", "extra_two_three"], ""),
        "name[extra]@http://foo.com": ("name", ["extra"], ""),
        "name[foo]": ("name", ["foo"], ""),
        "name[quux, strange];python_version<'2.7' and platform_version=='2'": ("name", ["quux", "strange"], "python_version<'2.7' and platform_version=='2'"),
        "name_foo; platform_release != \"custom -x\"": ("name-foo", [], "platform_release != \"custom -x\""),
        # The text that looks like an option in a quoted marker value is kept
        "name_foo; platform_release != 'custom -- kernel' --hash=sha256:deadbeef": ("name-foo", [], "platform_release != 'custom -- kernel'"),
        "name_foo==0.25\t--hash=sha256:deadbeef": ("name-foo", [], ""),
        # The options may be indented with tabs in the requirements files
        "name_foo==0.25 \t--hash=sha256:deadbeef": ("name-foo", [], ""),
        # Options containing `@` do not turn a version requirement into a URL
        "name_foo==0.25 --find-links https://user@example.org/links": (
            "name-foo",
            [],
            "",
        ),
        # The short options, e.g. `-C` for `--config-settings`
        "name_foo==0.25 -Ckey=value --hash=sha256:deadbeef": ("name-foo", [], ""),
        "name_foo==0.25 ; os_name=='a' --hash=sha256:deadbeef": ("name-foo", [], "os_name=='a'"),
        "name_foo[bar]": ("name-foo", ["bar"], ""),
        "name_foo[bar]==0.25": ("name-foo", ["bar"], ""),
        "name_foo[bar]==0.25 --hash=sha256:deadbeef": ("name-foo", ["bar"], ""),
        "name_foo[bar]==0.25 @ http://foo.com ; os_name=='a'": ("name-foo", ["bar"], "os_name=='a'"),
    }

    got = {}
    for case in want:
        parsed = requirement(case)
        got[case] = (parsed.name, parsed.extras, parsed.marker)
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_requirement_line_parsing)

def _test_direct_url_marker_detection(env):
    # A `;` after a direct URL starts a marker only if a complete marker
    # follows it, otherwise it is a part of the URL.
    url = "foo @ https://example.org/a"
    for text, is_marker in {
        "": False,
        " ": False,
        "'a' == 'b'": True,
        "'a' not in os_name": True,
        "(os_name == 'a'": False,
        "(os_name == 'a' or extra == 'b') and sys_platform == 'c'": True,
        "os.name == 'a'": True,
        "os_name == 'a' and": False,
        "os_name == 'a')": False,
        "os_name == os_name": True,
        "os_name not 'a'": False,
        "param/foo-1.0.whl": False,
        "platform.system == 'a'": False,
        "python_implementation == 'CPython'": True,
        # The string literals are validated as well
        "python_version == '\\N{DIGIT ONE}'": False,
        "python_version == '\\x3'": False,
        "python_version === '3'": True,
        "python_version ~= '3.1'": True,
        "unknown == 'a'": False,
    }.items():
        if is_marker:
            want = url + " ;" + text
        else:
            want = url + ";" + text
        env.expect.where(text = text).that_str(
            to_pep508(url + ";" + text),
        ).equals(want.rstrip())

_tests.append(_test_direct_url_marker_detection)

def _test_strip_extras(env):
    for line, want in [
        (" foo [bar] ==1.0", " foo  ==1.0"),
        ("-Ckey[0]=val", "-Ckey[0]=val"),
        (".[dev]", ".[dev]"),
        ("foo", "foo"),
        ("foo -C key[0]", "foo -C key[0]"),
        (
            "foo @ https://example.org/foo[1].whl",
            "foo @ https://example.org/foo[1].whl",
        ),
        ("foo [bar]==1", "foo ==1"),
        ("foo [bar]==1.0", "foo ==1.0"),
        (
            "foo==1.0 --hash=sha256:deadbeef",
            "foo==1.0 --hash=sha256:deadbeef",
        ),
        (
            "foo==1.0 ; python_version < '3.12' --hash=sha256:deadbeef",
            "foo==1.0 ; python_version < '3.12' --hash=sha256:deadbeef",
        ),
        (
            "foo[bar,baz] @ https://example.org/foo.whl",
            "foo @ https://example.org/foo.whl",
        ),
        ("foo[bar", "foo[bar"),
        ("foo[bar]", "foo"),
        (
            "foo[bar] @ https://example.org/a;b/foo.whl",
            "foo @ https://example.org/a;b/foo.whl",
        ),
        (
            "foo[bar] @ https://example.org/a[1]/foo.whl --hash=sha256:deadbeef",
            "foo @ https://example.org/a[1]/foo.whl --hash=sha256:deadbeef",
        ),
        (
            "foo[bar] @ https://example.org/foo.whl",
            "foo @ https://example.org/foo.whl",
        ),
        (
            "foo[bar]==1.0 --hash=sha256:deadbeef",
            "foo==1.0 --hash=sha256:deadbeef",
        ),
    ]:
        env.expect.where(line = line).that_str(strip_extras(line)).equals(want)

_tests.append(_test_strip_extras)

def requirement_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
