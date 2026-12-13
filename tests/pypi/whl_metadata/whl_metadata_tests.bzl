""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "subjects")
load(
    "//python/private/pypi:whl_metadata.bzl",
    "find_whl_metadata",
    "parse_entry_points",
    "parse_whl_metadata",
)  # buildifier: disable=bzl-visibility

_tests = []

def _test_empty(env):
    fake_path = struct(
        basename = "site-packages",
        readdir = lambda watch = None: [],
    )
    fail_messages = []
    find_whl_metadata(install_dir = fake_path, logger = struct(
        fail = fail_messages.append,
    ))
    env.expect.that_collection(fail_messages).contains_exactly([
        "The '*.dist-info' directory could not be found in 'site-packages'",
    ])

_tests.append(_test_empty)

def _test_contains_dist_info_but_no_metadata(env):
    fake_path = struct(
        basename = "site-packages",
        readdir = lambda watch = None: [
            struct(
                basename = "something.dist-info",
                is_dir = True,
                get_child = lambda basename: struct(
                    basename = basename,
                    exists = False,
                ),
            ),
        ],
    )
    fail_messages = []
    find_whl_metadata(install_dir = fake_path, logger = struct(
        fail = fail_messages.append,
    ))
    env.expect.that_collection(fail_messages).contains_exactly([
        "The METADATA file for the wheel could not be found in 'site-packages/something.dist-info'",
    ])

_tests.append(_test_contains_dist_info_but_no_metadata)

def _test_contains_metadata(env):
    fake_path = struct(
        basename = "site-packages",
        readdir = lambda watch = None: [
            struct(
                basename = "something.dist-info",
                is_dir = True,
                get_child = lambda basename: struct(
                    basename = basename,
                    exists = True,
                ),
            ),
        ],
    )
    fail_messages = []
    got = find_whl_metadata(install_dir = fake_path, logger = struct(
        fail = fail_messages.append,
    ))
    env.expect.that_collection(fail_messages).contains_exactly([])
    env.expect.that_str(got.basename).equals("METADATA")

_tests.append(_test_contains_metadata)

def _parse_whl_metadata(env, **kwargs):
    result = parse_whl_metadata(**kwargs)

    return env.expect.that_struct(
        struct(
            name = result.name,
            version = result.version,
            requires_dist = result.requires_dist,
            provides_extra = result.provides_extra,
        ),
        attrs = dict(
            name = subjects.str,
            version = subjects.str,
            requires_dist = subjects.collection,
            provides_extra = subjects.collection,
        ),
    )

def _test_parse_metadata_invalid(env):
    got = _parse_whl_metadata(
        env,
        contents = "",
    )
    got.name().equals("")
    got.version().equals("")
    got.requires_dist().contains_exactly([])
    got.provides_extra().contains_exactly([])

_tests.append(_test_parse_metadata_invalid)

def _test_parse_metadata_basic(env):
    got = _parse_whl_metadata(
        env,
        contents = """\
Name: foo
Version: 0.0.1
""",
    )
    got.name().equals("foo")
    got.version().equals("0.0.1")
    got.requires_dist().contains_exactly([])
    got.provides_extra().contains_exactly([])

_tests.append(_test_parse_metadata_basic)

def _test_parse_metadata_all(env):
    got = _parse_whl_metadata(
        env,
        contents = """\
Name: foo
Version: 0.0.1
Requires-Dist: bar; extra == "all"
Provides-Extra: all

Requires-Dist: this will be ignored
""",
    )
    got.name().equals("foo")
    got.version().equals("0.0.1")
    got.requires_dist().contains_exactly([
        "bar; extra == \"all\"",
    ])
    got.provides_extra().contains_exactly([
        "all",
    ])

_tests.append(_test_parse_metadata_all)

def _test_parse_metadata_without_provides_extra(env):
    got = _parse_whl_metadata(
        env,
        contents = """\
Name: foo
Version: 0.0.1
Requires-Dist: bar; python_version < "3.11" and extra == 'toml'
Requires-Dist: baz; "Rev.Ersed" == extra
Requires-Dist: dep @ https://x/dep.whl; extra == "url"
Requires-Dist: dep2 @ https://x/a;param/dep2.whl ; extra == 'param'
Requires-Dist: dep3 @ https://x/a;param/dep3.whl
Requires-Dist: dep4 @ https://x/dep4.whl;os_name==sys_platform or extra=="unquoted"
Requires-Dist: dep5 @ https://x/dep5.whl ; platform_release == 'a;b' and extra == 'quoted'
Requires-Dist: dep6 @ https://x/o'clock/dep6.whl;extra=="apostrophe"
""",
    )

    # The extras are from the markers, because there is no `Provides-Extra`.
    got.provides_extra().contains_exactly([
        "apostrophe",
        "param",
        "quoted",
        "rev_ersed",
        "toml",
        "unquoted",
        "url",
    ]).in_order()

    # The requirements are kept as they are written.
    got.requires_dist().contains_exactly([
        "bar; python_version < \"3.11\" and extra == 'toml'",
        "baz; \"Rev.Ersed\" == extra",
        "dep @ https://x/dep.whl; extra == \"url\"",
        "dep2 @ https://x/a;param/dep2.whl ; extra == 'param'",
        "dep3 @ https://x/a;param/dep3.whl",
        "dep4 @ https://x/dep4.whl;os_name==sys_platform or extra==\"unquoted\"",
        "dep5 @ https://x/dep5.whl ; platform_release == 'a;b' and extra == 'quoted'",
        "dep6 @ https://x/o'clock/dep6.whl;extra==\"apostrophe\"",
    ]).in_order()

_tests.append(_test_parse_metadata_without_provides_extra)

def _test_parse_metadata_empty_extra_in_markers(env):
    got = _parse_whl_metadata(
        env,
        contents = """\
Name: foo
Version: 0.0.1
Requires-Dist: bar; extra == ""
""",
    )

    # An empty name is the package without extras.
    got.provides_extra().contains_exactly([])

_tests.append(_test_parse_metadata_empty_extra_in_markers)

def _test_parse_metadata_provides_extra_and_markers(env):
    got = _parse_whl_metadata(
        env,
        contents = """\
Name: foo
Version: 0.0.1
Requires-Dist: bar; extra == "all"
Requires-Dist: baz; extra == "undeclared"
Provides-Extra: all
""",
    )
    got.provides_extra().contains_exactly(["all", "undeclared"]).in_order()

_tests.append(_test_parse_metadata_provides_extra_and_markers)

def _test_parse_metadata_multiline_license(env):
    got = _parse_whl_metadata(
        env,
        # NOTE: The trailing whitespace here is meaningful as an empty line
        # denotes the end of the header.
        contents = """\
Name: foo
Version: 0.0.1
License: some License
        
        some line
        
        another line
        
Requires-Dist: bar; extra == "all"
Provides-Extra: all

Requires-Dist: this will be ignored
""",
    )
    got.name().equals("foo")
    got.version().equals("0.0.1")
    got.requires_dist().contains_exactly([
        "bar; extra == \"all\"",
    ])
    got.provides_extra().contains_exactly([
        "all",
    ])

_tests.append(_test_parse_metadata_multiline_license)

def _test_parse_entry_points(env):
    got = parse_entry_points("""\
[something]
interesting # with comments

[console_scripts]
foo = foomod:main
# One which depends on extras:
foobar = importable.foomod:main_bar [bar, baz]

  # With a comment at the end
foobarbaz = foomod:main.attr # comment

# With extra and comment
foo_extra_comment = foomod:main [extra] # comment

[something else]
not very much interesting
""")
    env.expect.that_dict(got).contains_exactly({
        "foo": {
            "attribute": "main",
            "extras": "",
            "group": "console_scripts",
            "module": "foomod",
            "name": "foo",
        },
        "foo_extra_comment": {
            "attribute": "main",
            "extras": "extra",
            "group": "console_scripts",
            "module": "foomod",
            "name": "foo_extra_comment",
        },
        "foobar": {
            "attribute": "main_bar",
            "extras": "bar, baz",
            "group": "console_scripts",
            "module": "importable.foomod",
            "name": "foobar",
        },
        "foobarbaz": {
            "attribute": "main.attr",
            "extras": "",
            "group": "console_scripts",
            "module": "foomod",
            "name": "foobarbaz",
        },
    })

_tests.append(_test_parse_entry_points)

def _test_parse_entry_points_deduplicate(env):
    got = parse_entry_points("""\
[console_scripts]
FooBar = foomod:main
foobar = othermod:main
fooBAR = another:main

[gui_scripts]
FOOBAR = guimod:main
""")
    env.expect.that_dict(got).contains_exactly({
        "FooBar": {
            "attribute": "main",
            "extras": "",
            "group": "console_scripts",
            "module": "foomod",
            "name": "FooBar",
        },
    })

_tests.append(_test_parse_entry_points_deduplicate)

def _test_parse_metadata_crlf(env):
    got = _parse_whl_metadata(
        env,
        contents = "\r\n".join([
            "Name: foo",
            "Version: 0.0.1",
            "Requires-Dist: bar; extra == \"all\"",
            "Provides-Extra: all",
            "",
            "Requires-Dist: this will be ignored",
        ]),
    )
    got.name().equals("foo")
    got.version().equals("0.0.1")
    got.requires_dist().contains_exactly([
        "bar; extra == \"all\"",
    ])
    got.provides_extra().contains_exactly(["all"])

_tests.append(_test_parse_metadata_crlf)

def whl_metadata_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
