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

"""This module is for parsing PEP508 requires-dist and requirements lines.
"""

load("@pypackaging.bzl", "pypackaging")

_NAME_START_CHARS = (
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
)
_NAME_CHARS = _NAME_START_CHARS + "-_."

def requirement(spec):
    """Parse a PEP508 requirement line

    Args:
        spec: {type}`str` requirement line that will be parsed. The options
            of a `requirements.txt` line, e.g. `--hash`, are ignored.

    Returns:
        A struct with the information.
    """

    spec, _ = split_options(spec)

    head, semicolon, marker = spec.partition(";")
    name, at, url = head.partition("@")
    if at:
        # PEP 508 does not allow a version for the direct URL requirements,
        # but `name==version @ url` has always been accepted here, so that
        # the version of the distribution is known.
        name, _, _ = name.partition("==")

        # PEP 508 needs a whitespace between the URL and the marker, but
        # `name @ url; marker` is accepted by `pip` in the requirements files.
        spec = name + at + url.rstrip()
        if semicolon:
            spec += " ;" + marker

    req = pypackaging.requirements.parse(spec)

    return struct(
        # str: normalized PEP 503 package name using `-` separators.
        name = req.name,
        # str: normalized package name using `_` separators for Bazel labels.
        name_ = req.name.replace("-", "_"),
        # str: PEP 508 environment marker expression, or `""` if absent.
        marker = req.marker_str or "",
        # list[str]: sorted normalized extra names using `_` separators.
        extras = [e.replace("-", "_") for e in req.extras],
    )

def strip_extras(requirement_line):
    """Remove the extras from the requirement line.

    The rest of the line, e.g. the hashes and the other options, is kept
    byte for byte as it is written.

    Args:
        requirement_line: {type}`str` the requirement line, e.g.
            `foo[bar]==1.0 --hash=sha256:...`.

    Returns:
        The requirement line without the extras, e.g.
        `foo==1.0 --hash=sha256:...`.
    """

    # Only the package name prefix is read, so that the rest of the line, e.g.
    # a URL with a `;` or a `[`, is not parsed. The extras follow the name and
    # optional whitespace.
    rest = requirement_line.lstrip(" \t")
    if not rest:
        return requirement_line
    if rest[0] not in _NAME_START_CHARS:
        return requirement_line

    rest = rest.lstrip(_NAME_CHARS).lstrip(" \t")
    if not rest.startswith("["):
        return requirement_line

    bracket = len(requirement_line) - len(rest)
    end = requirement_line.find("]", bracket)
    if end < 0:
        return requirement_line

    return requirement_line[:bracket] + requirement_line[end + 1:]

def split_options(line):
    """Split the `requirements.txt` options, which are not a part of PEP 508.

    The options, e.g. `--hash=sha256:...` or `-C key=value`, start with a `-`
    that follows a whitespace. The quoted strings of the markers are skipped,
    because they may have such text as well.

    Args:
        line: {type}`str` the requirement line.

    Returns:
        {type}`tuple[str, str]` the PEP 508 requirement and the options.
    """
    if " -" not in line and "\t-" not in line:
        return line, ""

    quote = None
    prev = ""
    for i, c in enumerate(line.elems()):
        if quote:
            if c == quote:
                quote = None
        elif c in ("\"", "'"):
            quote = c
        elif c == "-" and prev in (" ", "\t"):
            return line[:i], line[i:]
        prev = c

    return line, ""
