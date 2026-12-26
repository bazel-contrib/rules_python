# Copyright 2023 The Bazel Authors. All rights reserved.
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

"Implementation of py_wheel rule"

load("@pypackaging.bzl", "pypackaging")
load(
    "//python/private/toolchains:shrubbery_toolchain.bzl",
    "get_shrubbery_tool",
)
load(":attributes.bzl", "CONFIG_SETTINGS_ATTR", "apply_config_settings_attr")
load(":py_info.bzl", "PyInfo")
load(":py_package.bzl", "py_package_lib")
load(":rule_builders.bzl", "ruleb")
load(":stamp_impl.bzl", "is_stamping_enabled")
load(
    ":toolchain_types.bzl",
    "SHRUBBERY_TOOLCHAIN_TYPE",
    "TARGET_TOOLCHAIN_TYPE",
)
load(":transition_labels.bzl", "TRANSITION_LABELS")

PyWheelInfo = provider(
    doc = "Information about a wheel produced by `py_wheel`",
    fields = {
        "name_file": (
            "File: A file containing the canonical name of the wheel (after " +
            "stamping, if enabled)."
        ),
        "wheel": "File: The wheel file itself.",
    },
)

_distribution_attrs = {
    "abi": attr.string(
        default = "none",
        doc = """
Python ABI tag. 'none' for pure-Python wheels.

Supports make variables, e.g. `abi = "$(PY_WHEEL_ABI_TAG)"`. See
{rule}`py_runtime_pair` for variables provided by the Python toolchain.

:::{versionchanged} 2.5.0
Python toolchain make variables (such as `$(PY_WHEEL_ABI_TAG)`) are available by
default.
:::
""",
    ),
    "compress": attr.bool(
        default = True,
        doc = "Enable compression of the final archive.",
    ),
    "distribution": attr.string(
        mandatory = True,
        doc = """\
Name of the distribution.

This should match the project name on PyPI. It's also the name that is used to
refer to the package in other packages' dependencies.

Workspace status keys are expanded using `{NAME}` format, for example:
 - `distribution = "package.{CLASSIFIER}"`
 - `distribution = "{DISTRIBUTION}"`

For the available keys, see <https://bazel.build/docs/user-manual#workspace-status>
""",
    ),
    "platform": attr.string(
        default = "any",
        doc = """
Supported platform. Use 'any' for pure-Python wheel.

If you have included platform-specific data, such as a .pyd or .so
extension module, you will need to specify the platform in standard
pip format. If you support multiple platforms, you can define
platform constraints, then use a select() to specify the appropriate
specifier, eg:

`
platform = select({
    "//platforms:windows_x86_64": "win_amd64",
    "//platforms:macos_x86_64": "macosx_10_7_x86_64",
    "//platforms:linux_x86_64": "manylinux2014_x86_64",
})
`

Supports make variables.

:::{versionchanged} 2.5.0
Supports make variables.
:::
""",
    ),
    "python_tag": attr.string(
        default = "py3",
        doc = """
Supported Python version(s), eg `py3`, `cp35.cp36`, etc.

Supports make variables, e.g. `python_tag = "$(PY_WHEEL_PYTHON_TAG)"`. See
{rule}`py_runtime_pair` for variables provided by the Python toolchain.

:::{versionchanged} 2.5.0
Python toolchain make variables (such as `$(PY_WHEEL_PYTHON_TAG)`) are available
by default.
:::
""",
    ),
    "stamp": attr.int(
        doc = """\
Whether to encode build information into the wheel. Possible values:

- `stamp = 1`: Always stamp the build information into the wheel, even in \
[--nostamp](https://docs.bazel.build/versions/main/user-manual.html#flag--stamp) builds. \
This setting should be avoided, since it potentially kills remote caching for the target and \
any downstream actions that depend on it.

- `stamp = 0`: Always replace build information by constant values. This gives good build result caching.

- `stamp = -1`: Embedding of build information is controlled by the \
[--[no]stamp](https://docs.bazel.build/versions/main/user-manual.html#flag--stamp) flag.

Stamped targets are not rebuilt unless their dependencies change.
        """,
        default = -1,
        values = [1, 0, -1],
    ),
    "version": attr.string(
        mandatory = True,
        doc = """\
Version number of the package.

Note that this attribute supports stamp format strings as well as 'make variables'.
For example:
  - `version = "1.2.3-{BUILD_TIMESTAMP}"`
  - `version = "{BUILD_EMBED_LABEL}"`
  - `version = "$(VERSION)"`

Note that Bazel's output filename cannot include the stamp information, as outputs must be known
during the analysis phase and the stamp data is available only during the action execution.

For the same reason a version with stamp format strings is used in the output filename as it is
written, without the PEP 440 normalization. The version in the wheel and in the name of the
wheel that the `.dist` target creates is normalized after stamping.

The [`py_wheel`](#py_wheel) macro produces a `.dist`-suffix target which creates a
`dist/` folder containing the wheel with the stamped name, suitable for publishing.

See [`py_wheel_dist`](#py_wheel_dist) for more info.
""",
    ),
    "_stamp_flag": attr.label(
        doc = "A setting used to determine whether or not the `--stamp` flag is enabled",
        default = Label("//python/private:stamp"),
    ),
}

_feature_flags = {}

ALLOWED_DATA_FILE_PREFIX = ("purelib", "platlib", "headers", "scripts", "data")
_requirement_attrs = {
    "extra_requires": attr.string_list_dict(
        doc = ("A mapping of [extras](https://peps.python.org/pep-0508/#extras) options to lists of requirements (similar to `requires`). This attribute " +
               "is mutually exclusive with `extra_requires_file`."),
    ),
    "extra_requires_files": attr.label_keyed_string_dict(
        doc = ("A mapping of requirements files (similar to `requires_file`) to the name of an [extras](https://peps.python.org/pep-0508/#extras) option " +
               "This attribute is mutually exclusive with `extra_requires`."),
        allow_files = True,
    ),
    "requires": attr.string_list(
        doc = ("List of requirements for this package. See the section on " +
               "[Declaring required dependency](https://setuptools.readthedocs.io/en/latest/userguide/dependency_management.html#declaring-dependencies) " +
               "for details and examples of the format of this argument. This " +
               "attribute is mutually exclusive with `requires_file`."),
    ),
    "requires_file": attr.label(
        doc = ("A file containing a list of requirements for this package. See the section on " +
               "[Declaring required dependency](https://setuptools.readthedocs.io/en/latest/userguide/dependency_management.html#declaring-dependencies) " +
               "for details and examples of the format of this argument. This " +
               "attribute is mutually exclusive with `requires`."),
        allow_single_file = True,
    ),
}

_entrypoint_attrs = {
    "console_scripts": attr.string_dict(
        doc = """\
Deprecated console_script entry points, e.g. `{'main': 'examples.wheel.main:main'}`.

Deprecated: prefer the `entry_points` attribute, which supports `console_scripts` as well as other entry points.
""",
    ),
    "entry_points": attr.string_list_dict(
        doc = """\
entry_points, e.g. `{'console_scripts': ['main = examples.wheel.main:main']}`.
""",
    ),
}

_other_attrs = {
    "add_path_prefix": attr.string(
        default = "",
        doc = """\
Path prefix to prepend to files added to the generated package.
This prefix will be prepended **after** the paths are first stripped of the prefixes
specified in `strip_path_prefixes`.

For example:
+ `"foo/"` will prepend to `"bar/baz/file.py"` as `"foo/bar/baz/file.py"`
+ `"foo_"` will prepend to `"bar/baz/file.py"` as `"foo_bar/baz/file.py"`
+ stripping `["bar/"]` and adding `"foo/"` will change `"bar/baz/file.py"` to `"foo/baz/file.py"`

:::{versionadded} 2.0.0
The {attr}`add_path_prefix` attribute was added.
:::
""",
    ),
    "author": attr.string(
        doc = "A string specifying the author of the package.",
        default = "",
    ),
    "author_email": attr.string(
        doc = "A string specifying the email address of the package author.",
        default = "",
    ),
    "classifiers": attr.string_list(
        doc = "A list of strings describing the categories for the package. For valid classifiers see <https://pypi.org/classifiers>",
    ),
    "data_files": attr.label_keyed_string_dict(
        doc = ("""
Mapping of data files to go into the wheel.

The keys are targets of files to include, and the values are the `.data`-relative
path to use.

Any file that is not normally installed inside site-packages goes into the .data
directory, named as the .dist-info directory but with the .data/ extension. If
the destination of a file or group of files ends in a `/`, the destination is a
folder and files are placed with their existing basenames under that folder.

For example:

```
":file1.txt": "data/file1.txt",   # Destination: <wheelname>.data/data/file1.txt
":file1.txt": "data/",            # Destination: <wheelname>.data/data/file1.txt
":file1.txt": "data/special.txt", # Destination: <wheelname>.data/data/special.txt

filegroup(name = "files", srcs = [":file1.txt", ":file2.txt"])
":files": "data/",                # Destinations: <wheelname>.data/data/file1.txt, <wheelname>.data/data/file2.txt
```

Allowed paths: {prefixes}

:::{{versionchanged}} 2.0.0
Values can end in slash (`/`) to indicate that all files of the target should
be moved under that directory.
:::
""".format(prefixes = ALLOWED_DATA_FILE_PREFIX)),
        allow_files = True,
    ),
    "description_content_type": attr.string(
        doc = ("The type of contents in description_file. " +
               "If not provided, the type will be inferred from the extension of description_file. " +
               "Also see <https://packaging.python.org/en/latest/specifications/core-metadata/#description-content-type>"),
    ),
    "description_file": attr.label(
        doc = "A file containing text describing the package.",
        allow_single_file = True,
    ),
    "extra_distinfo_files": attr.label_keyed_string_dict(
        doc = """
Extra files to add to distinfo directory in the archive.

The keys are targets of files to include, and the values are the destination
paths relative to the `.dist-info` directory.

The value supports a `strip_prefix|prefix` syntax:
- `strip_prefix`: removed from the beginning of the file's path relative to
  its repository root (e.g. `examples/wheel/`). It is ignored if the path does
  not start with it.
- `prefix`: prepended to the remaining path under `.dist-info/`.
- If `strip_prefix` is empty (e.g. `"|"` or `"|licenses"`), everything up to
  and including the first `.dist-info/` in the file's path is stripped; if
  there is none, the file's basename is used.

If `|` is not present:
- For single-file targets: the value is the relative destination path.
- For multi-file targets or values ending in `/`: the value is treated as a
  directory under `.dist-info/`, placing files using their basenames.

Files placed under `.dist-info/licenses/` are license files ({pep}`639`): each
one gets a `License-File` entry in `METADATA` with its path relative to that
directory, and `Metadata-Version` becomes `2.4`.

:::{versionchanged} VERSION_NEXT_FEATURE
Added `strip_prefix|prefix` path transformation support and `License-File`
entries for files under `.dist-info/licenses/`.
:::
""",
        allow_files = True,
    ),
    "homepage": attr.string(
        doc = "A string specifying the URL for the package homepage.",
        default = "",
    ),
    "license": attr.string(
        doc = "A string specifying the license of the package.",
        default = "",
    ),
    "license_expression": attr.string(
        doc = """
An SPDX license expression ({pep}`639`), e.g. `Apache-2.0 AND MIT`. Sets
`Metadata-Version` to `2.4`. Mutually exclusive with `license`.

:::{versionadded} VERSION_NEXT_FEATURE
The `license_expression` attribute was added.
:::
""",
        default = "",
    ),
    "metadata_fields": attr.string_list_dict(
        doc = """
A mapping of metadata field names to list of values.

Values are emitted as `Key: value` lines in `METADATA`. Multi-value fields
(such as `License-File`, `Classifier`, `Dynamic`) emit repeated lines.
Single-use fields (such as `Summary` or `License-Expression`) override the
generated values and use only the first value, except `Keywords`, whose values
are joined with `, `. A `License-Expression` replaces `License`. `Name` and
`Version` always come from `distribution` and `version`. A `Metadata-Version`
value replaces the generated one as given.

:::{versionadded} VERSION_NEXT_FEATURE
The `metadata_fields` attribute was added.
:::
""",
    ),
    "metadata_file": attr.label(
        doc = """
An RFC 822 formatted metadata file whose contents are merged into the generated
`METADATA` file. Single-use headers in this file take precedence over default
generated headers. Multi-use headers are appended unless the same header and
value are already generated. A `License-Expression` header replaces `License`.
The body after the first blank line is used as the description if
`description_file` is not set.

:::{versionadded} VERSION_NEXT_FEATURE
The `metadata_file` attribute was added.
:::
""",
        allow_single_file = True,
    ),
    "project_urls": attr.string_dict(
        doc = ("A string dict specifying additional browsable URLs for the project and corresponding labels, " +
               "where label is the key and url is the value. " +
               'e.g `{{"Bug Tracker": "http://bitbucket.org/tarek/distribute/issues/"}}`'),
    ),
    "python_requires": attr.string(
        doc = """
Python versions required by this distribution, e.g. '>=3.5,<3.7'.

Supports make variables, e.g. `python_requires = "==$(PY_MAJOR_DOT_MINOR).*"`.
See {rule}`py_runtime_pair` for variables provided by the Python toolchain.

:::{versionchanged} 2.5.0
Supports make variables.
:::
""",
        default = "",
    ),
    "strip_path_prefixes": attr.string_list(
        default = [],
        doc = """\
Path prefixes to strip from files added to the generated package.
Prefixes are checked **in order** and only the **first match** will be used.

For example:
+ `["foo", "foo/bar/baz"]` will strip `"foo/bar/baz/file.py"` to `"bar/baz/file.py"`
+ `["foo/bar/baz", "foo"]` will strip `"foo/bar/baz/file.py"` to `"file.py"` and
  `"foo/file2.py"` to `"file2.py"`
""",
    ),
    "summary": attr.string(
        doc = "A one-line summary of what the distribution does",
    ),
}

_PROJECT_URL_LABEL_LENGTH_LIMIT = 32
_DESCRIPTION_FILE_EXTENSION_TO_TYPE = {
    "md": "text/markdown",
    "rst": "text/x-rst",
}
_DEFAULT_DESCRIPTION_FILE_TYPE = "text/plain"

# The `.dist-info` subdirectory for PEP 639 license files.
_LICENSES_DIR = "licenses/"

# LINT.IfChange(single_use_metadata_fields)
_SINGLE_USE_METADATA_FIELDS = {
    # keep-sorted start
    "author": True,
    "author-email": True,
    "description-content-type": True,
    "download-url": True,
    "home-page": True,
    "keywords": True,
    "license": True,
    "license-expression": True,
    "maintainer": True,
    "maintainer-email": True,
    "metadata-version": True,
    "name": True,
    "requires-python": True,
    "summary": True,
    "version": True,
    # keep-sorted end
}
# LINT.ThenChange(
#     //crates/wheelmaker/src/lib.rs:single_use_metadata_fields,
#     //tools/wheelmaker.py:single_use_metadata_fields,
# )

def _calculate_distinfo_dest(file, spec, num_files):
    """Calculates the destination path of an `extra_distinfo_files` file.

    Args:
        file: the `File` to place in `.dist-info/`.
        spec: the `extra_distinfo_files` value for the target of `file`.
        num_files: the number of files in the target of `file`.

    Returns:
        str, the destination path relative to the `.dist-info` directory.
    """
    if "|" in spec:
        strip_prefix, _, prefix = spec.partition("|")
        file_path = py_package_lib.path_inside_wheel(file)
        if strip_prefix:
            if file_path.startswith(strip_prefix):
                rel_path = file_path[len(strip_prefix):]
            else:
                rel_path = file_path
        else:
            # Special case: empty strip_prefix looks for .dist-info/ in
            # file_path
            pos = file_path.find(".dist-info/")
            if pos != -1:
                rel_path = file_path[pos + len(".dist-info/"):]
            else:
                rel_path = file.basename
        if prefix and not prefix.endswith("/"):
            prefix = prefix + "/"
        return (prefix + rel_path).lstrip("/")
    elif num_files > 1 or spec.endswith("/"):
        dir_prefix = spec if spec.endswith("/") else spec + "/"
        return (dir_prefix + file.basename).lstrip("/")
    else:
        return spec

def _extra_distinfo_entries(ctx):
    """Expands `extra_distinfo_files` into destination and file pairs.

    Args:
        ctx: the `py_wheel` rule context.

    Returns:
        list[tuple[str, File]] of the destination path relative to the
        `.dist-info` directory and the file to put there.
    """
    entries = []
    for target, spec in ctx.attr.extra_distinfo_files.items():
        target_files = target[DefaultInfo].files.to_list()
        num_files = len(target_files)
        for f in target_files:
            entries.append((_calculate_distinfo_dest(f, spec, num_files), f))
    return entries

def _license_file_values(extra_distinfo_entries):
    """Returns the PEP 639 `License-File` values for the license files.

    The wheel spec stores license files under `.dist-info/licenses/` and the
    `License-File` values are their paths relative to that directory.

    Args:
        extra_distinfo_entries: the result of `_extra_distinfo_entries`.

    Returns:
        list[str] of the sorted `License-File` values.
    """
    values = []
    for dest, _ in extra_distinfo_entries:
        if dest.startswith(_LICENSES_DIR):
            values.append(dest[len(_LICENSES_DIR):])
    return sorted(values)

def _escape_filename_distribution_name(name):
    """Escape the distribution name component of a filename.

    See https://packaging.python.org/en/latest/specifications/binary-distribution-format/#escaping-and-unicode
    and https://packaging.python.org/en/latest/specifications/name-normalization/.

    Apart from the valid names according to the above, we also accept
    '{' and '}', which may be used as placeholders for stamping.
    """
    escaped = ""
    _inside_stamp_var = False
    for character in name.elems():
        if character == "{":
            _inside_stamp_var = True
            escaped += character
        elif character == "}":
            _inside_stamp_var = False
            escaped += character
        elif character.isalnum():
            escaped += character if _inside_stamp_var else character.lower()
        elif character in ["-", "_", "."]:
            if escaped == "":
                fail(
                    "A valid name must start with a letter or number.",
                    "Name '%s' does not." % name,
                )
            elif escaped.endswith("_"):
                pass
            else:
                escaped += "_"
        else:
            fail(
                "A valid name consists only of ASCII letters ",
                "and numbers, period, underscore and hyphen.",
                "Name '%s' has bad character '%s'." % (name, character),
            )
    if escaped.endswith("_"):
        fail(
            "A valid name must end with a letter or number.",
            "Name '%s' does not." % name,
        )
    return escaped

def _escape_filename_segment(segment):
    """Escape a segment of the wheel filename.

    See {pep}`PEP 427`
    """

    # TODO: this is wrong, isalnum replaces non-ascii letters, while we should
    # not replace them.
    # TODO: replace this with a regexp once starlark supports them.
    escaped = ""
    for character in segment.elems():
        # isalnum doesn't handle unicode characters properly.
        if character.isalnum() or character == ".":
            escaped += character
        elif not escaped.endswith("_"):
            escaped += "_"
    return escaped

def _normalize_version(version_str):
    """Normalize the version as per PEP 440.

    A version with the stamping placeholders, e.g. `{BUILD_TIMESTAMP}`, is
    left as it is, because what the placeholders expand to is only known when
    the wheel is built. The tool that builds the wheel normalizes the version
    after stamping and writes the real file name to the name file.

    Args:
        version_str: {type}`str` the version, which may have placeholders.

    Returns:
        {type}`str` the normalized version, or `version_str` if it has
        placeholders.
    """
    if "{" in version_str:
        return version_str

    return pypackaging.version.to_string(pypackaging.version.parse(version_str))

def _replace_make_variables(flag, ctx):
    """Replace $(VERSION) etc make variables in flag"""
    if "$" in flag:
        for varname, varsub in ctx.var.items():
            flag = flag.replace("$(%s)" % varname, varsub)
    return flag

def _input_file_to_arg(input_file):
    """Converts a File object to string for --input_file argument to wheelmaker"""
    return "%s;%s" % (py_package_lib.path_inside_wheel(input_file), input_file.path)

def _py_wheel_impl(ctx):
    abi = _replace_make_variables(ctx.attr.abi, ctx)
    platform = _replace_make_variables(ctx.attr.platform, ctx)
    python_requires = _replace_make_variables(ctx.attr.python_requires, ctx)
    python_tag = _replace_make_variables(ctx.attr.python_tag, ctx)
    version_str = _replace_make_variables(ctx.attr.version, ctx)

    filename_segments = [
        _escape_filename_distribution_name(ctx.attr.distribution),
        _normalize_version(version_str),
        _escape_filename_segment(python_tag),
        _escape_filename_segment(abi),
        _escape_filename_segment(platform),
    ]

    outfile = ctx.actions.declare_file("-".join(filename_segments) + ".whl")

    name_file = ctx.actions.declare_file(ctx.label.name + ".name")

    direct_pyi_files = []
    for dep in ctx.attr.deps:
        if PyInfo in dep:
            direct_pyi_files.extend(dep[PyInfo].direct_pyi_files.to_list())

    inputs_to_package = depset(
        direct = ctx.files.deps + direct_pyi_files,
    )

    # Inputs to this rule which are not to be packaged.
    # Currently this is only the description file (if used).
    other_inputs = []

    # Wrap the inputs into a file to reduce command line length, deferring
    # depset expansion to execution time via Args.add_all with map_each.
    packageinputfile = ctx.actions.declare_file(ctx.attr.name + "_target_wrapped_inputs.txt")
    package_args = ctx.actions.args()
    package_args.set_param_file_format("multiline")
    package_args.add_all(inputs_to_package, map_each = _input_file_to_arg)
    ctx.actions.write(output = packageinputfile, content = package_args)
    other_inputs.append(packageinputfile)

    args = ctx.actions.args()
    args.add("--name", ctx.attr.distribution)
    args.add("--version", version_str)
    args.add("--python_tag", python_tag)
    args.add("--abi", abi)
    args.add("--platform", platform)
    args.add("--out", outfile)
    args.add("--name_file", name_file)
    args.add_all(ctx.attr.strip_path_prefixes, format_each = "--strip_path_prefix=%s")
    args.add("--path_prefix", ctx.attr.add_path_prefix)

    # Pass workspace status files if stamping is enabled
    if is_stamping_enabled(ctx.attr):
        args.add("--volatile_status_file", ctx.version_file)
        args.add("--stable_status_file", ctx.info_file)
        other_inputs.extend([ctx.version_file, ctx.info_file])

    args.add("--input_file_list", packageinputfile)

    # Note: Description file and version are not embedded into metadata.txt yet,
    # it will be done later by wheelmaker script.
    if ctx.attr.license and ctx.attr.license_expression:
        fail(
            "`license` and `license_expression` are mutually exclusive on {}".format(
                ctx.label,
            ),
        )

    extra_distinfo_entries = _extra_distinfo_entries(ctx)
    license_files = _license_file_values(extra_distinfo_entries)

    metadata_version = "2.1"
    if ctx.attr.license_expression or license_files:
        metadata_version = "2.4"
    for k, values in ctx.attr.metadata_fields.items():
        kl = k.lower()
        if values and kl in ("license-expression", "license-file"):
            metadata_version = "2.4"

    single_use = {}
    multi_use = []

    single_use["metadata-version"] = ("Metadata-Version", metadata_version)
    single_use["name"] = ("Name", ctx.attr.distribution)

    if ctx.attr.author:
        single_use["author"] = ("Author", ctx.attr.author)
    if ctx.attr.author_email:
        single_use["author-email"] = ("Author-email", ctx.attr.author_email)
    if ctx.attr.homepage:
        single_use["home-page"] = ("Home-page", ctx.attr.homepage)
    if ctx.attr.license:
        single_use["license"] = ("License", ctx.attr.license)
    if ctx.attr.license_expression:
        single_use["license-expression"] = (
            "License-Expression",
            ctx.attr.license_expression,
        )
    if ctx.attr.description_content_type:
        single_use["description-content-type"] = (
            "Description-Content-Type",
            ctx.attr.description_content_type,
        )
    elif ctx.attr.description_file:
        # infer the content type from description file extension.
        description_file_type = _DESCRIPTION_FILE_EXTENSION_TO_TYPE.get(
            ctx.file.description_file.extension,
            _DEFAULT_DESCRIPTION_FILE_TYPE,
        )
        single_use["description-content-type"] = (
            "Description-Content-Type",
            description_file_type,
        )
    if ctx.attr.summary:
        single_use["summary"] = ("Summary", ctx.attr.summary)

    for label, url in sorted(ctx.attr.project_urls.items()):
        if len(label) > _PROJECT_URL_LABEL_LENGTH_LIMIT:
            fail(
                "`label` {} in `project_urls` is too long. It is limited to {} characters.".format(
                    len(label),
                    _PROJECT_URL_LABEL_LENGTH_LIMIT,
                ),
            )
        multi_use.append(("Project-URL", "%s, %s" % (label, url)))

    for c in ctx.attr.classifiers:
        multi_use.append(("Classifier", c))

    # `Requires-Python` is single-use, but older releases wrote it here,
    # between the `Classifier` and `Requires-Dist` lines; keep that order so
    # existing wheels do not change.
    requires_python_index = len(multi_use)
    if python_requires:
        single_use["requires-python"] = ("Requires-Python", python_requires)

    if ctx.attr.requires and ctx.attr.requires_file:
        fail("`requires` and `requires_file` are mutually exclusive. Please update {}".format(ctx.label))

    for requires in ctx.attr.requires:
        multi_use.append(("Requires-Dist", requires))
    if ctx.attr.requires_file:
        # The @ prefixed paths will be resolved by the PyWheel action.
        # Expanding each line containing a constraint in place of this
        # directive.
        multi_use.append(("Requires-Dist", "@%s" % ctx.file.requires_file.path))
        other_inputs.append(ctx.file.requires_file)

    if ctx.attr.extra_requires and ctx.attr.extra_requires_files:
        fail("`extra_requires` and `extra_requires_files` are mutually exclusive. Please update {}".format(ctx.label))
    for option, option_requirements in sorted(ctx.attr.extra_requires.items()):
        multi_use.append(("Provides-Extra", option))
        for requirement in option_requirements:
            multi_use.append((
                "Requires-Dist",
                "%s; extra == '%s'" % (requirement, option),
            ))
    extra_requires_files = {}
    for option_requires_target, option in ctx.attr.extra_requires_files.items():
        if option in extra_requires_files:
            fail("Duplicate `extra_requires_files` option '{}' found on target {}".format(option, ctx.label))
        option_requires_files = option_requires_target[DefaultInfo].files.to_list()
        if len(option_requires_files) != 1:
            fail("Labels in `extra_requires_files` must result in a single file, but {label} provides {files} from {owner}".format(
                label = ctx.label,
                files = option_requires_files,
                owner = option_requires_target.label,
            ))
        extra_requires_files.update({option: option_requires_files[0]})

    for option, option_requires_file in sorted(extra_requires_files.items()):
        multi_use.append(("Provides-Extra", option))
        multi_use.append((
            # The @ prefixed paths will be resolved by the PyWheel action.
            # Expanding each line containing a constraint in place of this
            # directive and appending the extra option.
            "Requires-Dist",
            "@%s; extra == '%s'" % (option_requires_file.path, option),
        ))
        other_inputs.append(option_requires_file)

    # Process metadata_fields
    for key, values in ctx.attr.metadata_fields.items():
        kl = key.lower()
        if kl in ("name", "version"):
            # Always taken from the `distribution` and `version` attributes.
            continue
        if kl in _SINGLE_USE_METADATA_FIELDS:
            if not values:
                continue
            if kl in single_use:
                # Keep the generated spelling of the field name.
                key = single_use[kl][0]
            val = ", ".join(values) if kl == "keywords" else values[0]
            single_use[kl] = (key, val)
        else:
            for val in values:
                multi_use.append((key, val))

    # PEP 639: `License` and `License-Expression` are mutually exclusive.
    if "license-expression" in single_use:
        single_use.pop("license", None)

    # PEP 639 requires a `License-File` entry for every license file.
    listed_license_files = {}
    for key, value in multi_use:
        if key.lower() == "license-file":
            listed_license_files[value] = True
    for license_file in license_files:
        if license_file not in listed_license_files:
            multi_use.append(("License-File", license_file))

    metadata_lines = []
    for kl in ("metadata-version", "name"):
        k, v = single_use.pop(kl)
        metadata_lines.append("%s: %s" % (k, v))

    requires_python = single_use.pop("requires-python", None)
    for k, v in single_use.values():
        metadata_lines.append("%s: %s" % (k, v))

    for i, (k, v) in enumerate(multi_use):
        if i == requires_python_index and requires_python:
            metadata_lines.append("%s: %s" % requires_python)
        metadata_lines.append("%s: %s" % (k, v))
    if requires_python_index == len(multi_use) and requires_python:
        metadata_lines.append("%s: %s" % requires_python)

    metadata_file = ctx.actions.declare_file(ctx.attr.name + ".metadata.txt")
    ctx.actions.write(
        output = metadata_file,
        content = "\n".join(metadata_lines) + "\n",
    )
    other_inputs.append(metadata_file)
    args.add("--metadata_file", metadata_file)

    if ctx.file.metadata_file:
        other_inputs.append(ctx.file.metadata_file)
        args.add("--merge_metadata_file", ctx.file.metadata_file)

    # Merge console_scripts into entry_points.
    entrypoints = dict(ctx.attr.entry_points)  # Copy so we can mutate it
    if ctx.attr.console_scripts:
        # Copy a console_scripts group that may already exist, so we can mutate it.
        console_scripts = list(entrypoints.get("console_scripts", []))
        entrypoints["console_scripts"] = console_scripts
        for name, ref in ctx.attr.console_scripts.items():
            console_scripts.append("{name} = {ref}".format(name = name, ref = ref))

    # If any entry_points are provided, construct the file here and add it to the files to be packaged.
    # see: https://packaging.python.org/specifications/entry-points/
    if entrypoints:
        lines = []
        for group, entries in sorted(entrypoints.items()):
            if lines:
                # Blank line between groups
                lines.append("")
            lines.append("[{group}]".format(group = group))
            lines += sorted(entries)
        entry_points_file = ctx.actions.declare_file(ctx.attr.name + "_entry_points.txt")
        content = "\n".join(lines)
        ctx.actions.write(output = entry_points_file, content = content)
        other_inputs.append(entry_points_file)
        args.add("--entry_points_file", entry_points_file)

    if ctx.attr.description_file:
        description_file = ctx.file.description_file
        args.add("--description_file", description_file)
        other_inputs.append(description_file)

    if not ctx.attr.compress:
        args.add("--no_compress")

    for dest, f in extra_distinfo_entries:
        other_inputs.append(f)
        args.add("--extra_distinfo_file", dest + ";" + f.path)

    for target, filename in ctx.attr.data_files.items():
        target_files = target[DefaultInfo].files.to_list()
        if len(target_files) != 1 and not filename.endswith("/"):
            fail(
                "Multi-file target listed in data_files %s, this is only supported when specifying a folder path (i.e. a path ending in '/')",
                filename,
            )

        if filename.partition("/")[0] not in ALLOWED_DATA_FILE_PREFIX:
            fail(
                "The target data file must start with one of these prefixes: '%s'.  Target filepath: '%s'" %
                (
                    ",".join(ALLOWED_DATA_FILE_PREFIX),
                    filename,
                ),
            )

        for file in target_files:
            final_filename = filename + file.basename if filename.endswith("/") else filename

            other_inputs.extend(target_files)
            args.add(
                "--data_files",
                final_filename + ";" + file.path,
            )

    tool = get_shrubbery_tool(ctx, "wheelmaker", ctx.attr._wheelmaker)
    prefix_args = ctx.actions.args()
    prefix_args.add_all(tool.prefix_args)
    ctx.actions.run(
        mnemonic = "PyWheel",
        inputs = depset(direct = other_inputs, transitive = [inputs_to_package]),
        outputs = [outfile, name_file],
        arguments = [prefix_args, args],
        executable = tool.executable[DefaultInfo].files_to_run,
        toolchain = tool.toolchain,
        # The default shell env is used to better support toolchains that look
        # up python at runtime using PATH.
        use_default_shell_env = True,
        progress_message = "Building wheel {}".format(ctx.label),
    )
    return [
        DefaultInfo(
            files = depset([outfile]),
            runfiles = ctx.runfiles(files = [outfile]),
        ),
        PyWheelInfo(
            wheel = outfile,
            name_file = name_file,
        ),
    ]

def _concat_dicts(*dicts):
    result = {}
    for d in dicts:
        result.update(d)
    return result

py_wheel_lib = struct(
    implementation = _py_wheel_impl,
    attrs = _concat_dicts(
        {
            "deps": attr.label_list(
                doc = """\
Targets to be included in the distribution.

The targets to package are usually `py_library` rules or filesets (for packaging data files).

Note it's usually better to package `py_library` targets and use
`entry_points` attribute to specify `console_scripts` than to package
`py_binary` rules. `py_binary` targets would wrap a executable script that
tries to locate `.runfiles` directory which is not packaged in the wheel.
""",
            ),
            "_wheelmaker": attr.label(
                executable = True,
                cfg = "exec",
                default = "//tools:wheelmaker",
            ),
        },
        _distribution_attrs,
        _feature_flags,
        _requirement_attrs,
        _entrypoint_attrs,
        _other_attrs,
        CONFIG_SETTINGS_ATTR,
    ),
)

def _transition_wheel_impl(settings, attr):
    """Transition for py_wheel."""
    return apply_config_settings_attr(dict(settings), attr)

py_wheel = ruleb.Rule(
    implementation = py_wheel_lib.implementation,
    doc = """
Internal rule used by the [py_wheel macro](#py_wheel).

These intentionally have the same name to avoid sharp edges with Bazel macros.
For example, a `bazel query` for a user's `py_wheel` macro expands to `py_wheel` targets,
in the way they expect.
""",
    attrs = py_wheel_lib.attrs,
    cfg = transition(
        implementation = _transition_wheel_impl,
        inputs = TRANSITION_LABELS,
        outputs = TRANSITION_LABELS,
    ),
    toolchains = [
        ruleb.ToolchainType(TARGET_TOOLCHAIN_TYPE, mandatory = False),
        ruleb.ToolchainType(SHRUBBERY_TOOLCHAIN_TYPE, mandatory = False),
    ],
).build()
