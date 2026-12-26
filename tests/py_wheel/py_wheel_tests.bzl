# Copyright 2023 The Bazel Authors. All rights reserved.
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
"""Test for py_wheel."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching", "subjects")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:packaging.bzl", "py_wheel")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility

_basic_tests = []
_tests = []

def _test_metadata(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
    )
    analysis_test(
        name = name,
        impl = _test_metadata_impl,
        target = name + "_subject",
    )

def _test_metadata_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains_exactly([
        env.expect.meta.format_str("Name: mydist_{test_name}"),
        "Metadata-Version: 2.1",
        "",
    ])

_tests.append(_test_metadata)

def _test_data(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_data",
        distribution = "mydist_" + name,
        version = "0.0.0",
        data_files = {
            "source_name": "scripts/wheel_name",
        },
    )
    analysis_test(
        name = name,
        impl = _test_data_impl,
        target = name + "_data",
    )

def _test_data_impl(env, target):
    action = env.expect.that_target(target).action_named(
        "PyWheel",
    )
    action.contains_at_least_args(["--data_files", "scripts/wheel_name;tests/py_wheel/source_name"])
    action.contains_at_least_inputs(["tests/py_wheel/source_name"])

_tests.append(_test_data)

def _test_data_bad_path(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_data",
        distribution = "mydist_" + name,
        version = "0.0.0",
        data_files = {
            "source_name": "unsupported_path/wheel_name",
        },
    )
    analysis_test(
        name = name,
        impl = _test_data_bad_path_impl,
        target = name + "_data",
        expect_failure = True,
    )

def _test_data_bad_path_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("target data file must start with"),
    )

_tests.append(_test_data_bad_path)

def _test_data_bad_path_but_right_prefix(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_data",
        distribution = "mydist_" + name,
        version = "0.0.0",
        data_files = {
            "source_name": "scripts2/wheel_name",
        },
    )
    analysis_test(
        name = name,
        impl = _test_data_bad_path_but_right_prefix_impl,
        target = name + "_data",
        expect_failure = True,
    )

def _test_data_bad_path_but_right_prefix_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("target data file must start with"),
    )

_tests.append(_test_data_bad_path_but_right_prefix)

def _test_content_type_from_attr(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        description_content_type = "text/x-rst",
    )
    analysis_test(
        name = name,
        impl = _test_content_type_from_attr_impl,
        target = name + "_subject",
    )

def _test_content_type_from_attr_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains(
        "Description-Content-Type: text/x-rst",
    )

_tests.append(_test_content_type_from_attr)

def _test_content_type_from_description(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        description_file = "desc.md",
    )
    analysis_test(
        name = name,
        impl = _test_content_type_from_description_impl,
        target = name + "_subject",
    )

def _test_content_type_from_description_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains(
        "Description-Content-Type: text/markdown",
    )

_tests.append(_test_content_type_from_description)

def _test_config_settings(name):
    rt_util.helper_target(
        native.config_setting,
        name = "is_py_310",
        flag_values = {
            labels.PYTHON_VERSION_MAJOR_MINOR: "3.10",
        },
    )
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = select({
            ":is_py_310": "3.10",
            "//conditions:default": "not-3.10",
        }),
        config_settings = {
            labels.PYTHON_VERSION: "3.10",
        },
    )
    analysis_test(
        name = name,
        impl = _test_config_settings_impl,
        target = name + "_subject",
        config_settings = {
            # Ensure a different value than the target under test.
            labels.PYTHON_VERSION: "3.11",
        },
    )

def _test_config_settings_impl(env, target):
    env.expect.that_target(target).attr(
        "version",
        factory = subjects.str,
    ).equals("3.10")

_tests.append(_test_config_settings)

def _test_default_make_variables(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        abi = "$(PY_WHEEL_ABI_TAG)",
        config_settings = {
            labels.PY_FREETHREADED: "yes",
            labels.PYTHON_VERSION: "3.13",
        },
        distribution = "mydist_" + name,
        platform = "linux_$(PY_IMPLEMENTATION_NAME)_$(PY_ABI_FLAGS)",
        python_requires = "==$(PY_MAJOR_DOT_MINOR).*",
        python_tag = (
            "$(PY_WHEEL_PYTHON_TAG)." +
            "$(PY_WHEEL_IMPLEMENTATION_TAG)$(PY_MAJOR)$(PY_MINOR)." +
            "py$(PY_MAJOR_MINOR_NODOT)"
        ),
        version = "1.0.0",
    )
    analysis_test(
        name = name,
        impl = _test_default_make_variables_impl,
        target = name + "_subject",
    )

def _test_default_make_variables_impl(env, target):
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/mydist_{test_name}-1.0.0-" +
        "cp313.cp313.py313-cp313t-linux_cpython_t.whl",
    ])
    action = env.expect.that_target(target).action_named("PyWheel")
    action.contains_at_least_args([
        "--version",
        "1.0.0",
        "--python_tag",
        "cp313.cp313.py313",
        "--abi",
        "cp313t",
        "--platform",
        "linux_cpython_t",
    ])
    metadata_action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    metadata_action.content().split("\n").contains(
        "Requires-Python: ==3.13.*",
    )

_tests.append(_test_default_make_variables)

def _test_version_normalization(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "v01.0-DEV_3+Ubuntu_r7",
    )
    analysis_test(
        name = name,
        impl = _test_version_normalization_impl,
        target = name + "_subject",
    )

def _test_version_normalization_impl(env, target):
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/mydist_{test_name}-1.0.dev3+ubuntu.r7-py3-none-any.whl",
    ])

_tests.append(_test_version_normalization)

def _test_version_with_placeholders_is_not_normalized(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "v01.0-DEV_{BUILD_TIMESTAMP}+Ubuntu_{BUILD_USER}",
    )
    analysis_test(
        name = name,
        impl = _test_version_with_placeholders_is_not_normalized_impl,
        target = name + "_subject",
    )

def _test_version_with_placeholders_is_not_normalized_impl(env, target):
    # The version is normalized after stamping by the tool that builds the
    # wheel.
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/mydist_{test_name}-v01.0-DEV_{{BUILD_TIMESTAMP}}+Ubuntu_{{BUILD_USER}}-py3-none-any.whl",
    ])

_tests.append(_test_version_with_placeholders_is_not_normalized)

def _make_vars_impl(ctx):
    return [platform_common.TemplateVariableInfo(ctx.attr.vars)]

_make_vars = rule(
    implementation = _make_vars_impl,
    attrs = {
        "vars": attr.string_dict(),
    },
)

def _test_custom_make_variables(name):
    rt_util.helper_target(
        _make_vars,
        name = name + "_vars",
        vars = {
            "PLATFORM": "manylinux2014_x86_64",
            "VERSION": "1.2.3",
        },
    )
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        abi = "$(PY_WHEEL_ABI_TAG)",
        config_settings = {
            labels.PYTHON_VERSION: "3.12",
        },
        distribution = "mydist_" + name,
        platform = "$(PLATFORM)",
        python_tag = "$(PY_WHEEL_PYTHON_TAG)",
        toolchains = [name + "_vars"],
        version = "$(VERSION)",
    )
    analysis_test(
        name = name,
        impl = _test_custom_make_variables_impl,
        target = name + "_subject",
    )

def _test_custom_make_variables_impl(env, target):
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/mydist_{test_name}-1.2.3-cp312-cp312-" +
        "manylinux2014_x86_64.whl",
    ])
    action = env.expect.that_target(target).action_named("PyWheel")
    action.contains_at_least_args([
        "--version",
        "1.2.3",
        "--python_tag",
        "cp312",
        "--abi",
        "cp312",
        "--platform",
        "manylinux2014_x86_64",
    ])

_tests.append(_test_custom_make_variables)

def _test_license_expression(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        license_expression = "Apache-2.0 AND MIT",
    )
    analysis_test(
        name = name,
        impl = _test_license_expression_impl,
        target = name + "_subject",
    )

def _test_license_expression_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains_at_least([
        "Metadata-Version: 2.4",
        "License-Expression: Apache-2.0 AND MIT",
    ])

_tests.append(_test_license_expression)

def _test_license_expression_mutual_exclusion(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        license = "Apache-2.0",
        license_expression = "Apache-2.0",
    )
    analysis_test(
        name = name,
        impl = _test_license_expression_mutual_exclusion_impl,
        target = name + "_subject",
        expect_failure = True,
    )

def _test_license_expression_mutual_exclusion_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches(
            "`license` and `license_expression` are mutually exclusive",
        ),
    )

_tests.append(_test_license_expression_mutual_exclusion)

def _test_metadata_fields(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        summary = "old summary",
        metadata_fields = {
            "Dynamic": ["classifiers"],
            "Keywords": ["bazel", "wheel"],
            "License-File": ["LICENSE", "NOTICE"],
            "Summary": ["new summary"],
        },
    )
    analysis_test(
        name = name,
        impl = _test_metadata_fields_impl,
        target = name + "_subject",
    )

def _test_metadata_fields_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains_at_least([
        "Metadata-Version: 2.4",
        "Summary: new summary",
        "Keywords: bazel, wheel",
        "License-File: LICENSE",
        "License-File: NOTICE",
        "Dynamic: classifiers",
    ])
    action.content().split("\n").not_contains("Summary: old summary")

_tests.append(_test_metadata_fields)

def _test_metadata_file(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        metadata_file = "desc.md",
    )
    analysis_test(
        name = name,
        impl = _test_metadata_file_impl,
        target = name + "_subject",
    )

def _test_metadata_file_impl(env, target):
    action = env.expect.that_target(target).action_named("PyWheel")
    action.contains_at_least_args([
        "--merge_metadata_file",
        "tests/py_wheel/desc.md",
    ])
    action.contains_at_least_inputs(["tests/py_wheel/desc.md"])

_tests.append(_test_metadata_file)

def _test_extra_distinfo_files_strip_prefix(name):
    rt_util.helper_target(
        native.filegroup,
        name = name + "_files",
        srcs = ["desc.md", "source_name"],
    )
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        extra_distinfo_files = {
            ":" + name + "_files": "tests/py_wheel/|licenses",
            "source_name": "licenses/NOTICE",
        },
    )
    analysis_test(
        name = name,
        impl = _test_extra_distinfo_files_strip_prefix_impl,
        target = name + "_subject",
    )

def _test_extra_distinfo_files_strip_prefix_impl(env, target):
    action = env.expect.that_target(target).action_named("PyWheel")
    action.contains_at_least_args([
        "--extra_distinfo_file",
        "licenses/desc.md;tests/py_wheel/desc.md",
        "--extra_distinfo_file",
        "licenses/source_name;tests/py_wheel/source_name",
        "--extra_distinfo_file",
        "licenses/NOTICE;tests/py_wheel/source_name",
    ])

_tests.append(_test_extra_distinfo_files_strip_prefix)

def _metadata_lines_with_prefix(target, prefix):
    """Returns the lines of the generated metadata.txt starting with `prefix`.

    Args:
        target: the `py_wheel` target under test.
        prefix: the line prefix to keep, e.g. `"License-File: "`.

    Returns:
        list[str] of the matching lines, in file order.
    """
    lines = []
    for action in target.actions:
        for output in action.outputs.to_list():
            if not output.basename.endswith(".metadata.txt"):
                continue
            for line in action.content.split("\n"):
                if line.startswith(prefix):
                    lines.append(line)
    return lines

def _test_license_files_from_extra_distinfo_files(name):
    rt_util.helper_target(
        native.filegroup,
        name = name + "_files",
        srcs = ["desc.md", "source_name"],
    )
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        extra_distinfo_files = {
            ":" + name + "_files": "tests/py_wheel/|licenses/group",
            "source_name": "licenses/NOTICE",
        },
        metadata_fields = {
            "License-File": ["NOTICE"],
        },
    )
    analysis_test(
        name = name,
        impl = _test_license_files_from_extra_distinfo_files_impl,
        target = name + "_subject",
    )

def _test_license_files_from_extra_distinfo_files_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains("Metadata-Version: 2.4")

    # Paths are relative to `.dist-info/licenses/` and listed once each.
    env.expect.that_collection(
        _metadata_lines_with_prefix(target, "License-File: "),
    ).contains_exactly([
        "License-File: NOTICE",
        "License-File: group/desc.md",
        "License-File: group/source_name",
    ])

_tests.append(_test_license_files_from_extra_distinfo_files)

def _test_no_license_files_keeps_metadata_version(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        extra_distinfo_files = {
            "source_name": "NOTICE",
        },
    )
    analysis_test(
        name = name,
        impl = _test_no_license_files_keeps_metadata_version_impl,
        target = name + "_subject",
    )

def _test_no_license_files_keeps_metadata_version_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )
    action.content().split("\n").contains("Metadata-Version: 2.1")
    env.expect.that_collection(
        _metadata_lines_with_prefix(target, "License-File: "),
    ).has_size(0)

_tests.append(_test_no_license_files_keeps_metadata_version)

def _test_license_expression_replaces_license_field(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        license_expression = "MIT",
        metadata_fields = {
            "License": ["MIT License"],
        },
    )
    analysis_test(
        name = name,
        impl = _test_license_expression_replaces_license_field_impl,
        target = name + "_subject",
    )

def _test_license_expression_replaces_license_field_impl(env, target):
    env.expect.that_collection(
        _metadata_lines_with_prefix(target, "License"),
    ).contains_exactly(["License-Expression: MIT"])

_tests.append(_test_license_expression_replaces_license_field)

def _test_extra_distinfo_files_dest(name):
    rt_util.helper_target(
        native.filegroup,
        name = name + "_files",
        srcs = ["desc.md", "source_name"],
    )
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        extra_distinfo_files = {
            ":" + name + "_files": "group",
            "desc.md": "|licenses",
            "source_name": "notices/",
        },
    )
    analysis_test(
        name = name,
        impl = _test_extra_distinfo_files_dest_impl,
        target = name + "_subject",
    )

def _test_extra_distinfo_files_dest_impl(env, target):
    action = env.expect.that_target(target).action_named("PyWheel")
    action.contains_at_least_args([
        # A multi-file target without `|` goes into a directory.
        "--extra_distinfo_file",
        "group/desc.md;tests/py_wheel/desc.md",
        "--extra_distinfo_file",
        "group/source_name;tests/py_wheel/source_name",
        # An empty strip_prefix without `.dist-info/` uses the basename.
        "--extra_distinfo_file",
        "licenses/desc.md;tests/py_wheel/desc.md",
        # A value ending in `/` is a directory.
        "--extra_distinfo_file",
        "notices/source_name;tests/py_wheel/source_name",
    ])

_tests.append(_test_extra_distinfo_files_dest)

def _test_metadata_fields_keep_generated_names(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist_" + name,
        version = "0.0.0",
        summary = "old summary",
        metadata_fields = {
            "name": ["other"],
            "summary": ["new summary"],
            "version": ["9.9.9"],
        },
    )
    analysis_test(
        name = name,
        impl = _test_metadata_fields_keep_generated_names_impl,
        target = name + "_subject",
    )

def _test_metadata_fields_keep_generated_names_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )

    # `Name` and `Version` come from the attributes, and overrides keep the
    # generated spelling of the field name.
    action.content().split("\n").contains_exactly([
        "Metadata-Version: 2.1",
        "Name: mydist_test_metadata_fields_keep_generated_names",
        "Summary: new summary",
        "",
    ])

_tests.append(_test_metadata_fields_keep_generated_names)

def _test_metadata_field_order(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist",
        version = "0.0.0",
        classifiers = ["Typing :: Typed"],
        project_urls = {"Home": "https://example.com"},
        python_requires = ">=3.9",
        requires = ["foo"],
        summary = "A summary",
    )
    analysis_test(
        name = name,
        impl = _test_metadata_field_order_impl,
        target = name + "_subject",
    )

def _test_metadata_field_order_impl(env, target):
    action = env.expect.that_target(target).action_generating(
        "{package}/{name}.metadata.txt",
    )

    # The order matches older releases, so existing wheels do not change.
    action.content().split("\n").contains_exactly([
        "Metadata-Version: 2.1",
        "Name: mydist",
        "Summary: A summary",
        "Project-URL: Home, https://example.com",
        "Classifier: Typing :: Typed",
        "Requires-Python: >=3.9",
        "Requires-Dist: foo",
        "",
    ]).in_order()

_tests.append(_test_metadata_field_order)

def py_wheel_test_suite(name):
    test_suite(
        name = name,
        basic_tests = _basic_tests,
        tests = _tests,
    )
