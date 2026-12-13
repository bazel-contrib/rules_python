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

def requirement(spec):
    """Parse a PEP508 requirement line

    Args:
        spec: {type}`str` requirement line that will be parsed. The options
            of a `requirements.txt` line, e.g. `--hash`, are ignored.

    Returns:
        A struct with the information.
    """

    req = pypackaging.requirements.parse(to_pep508(spec))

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

def to_pep508(line):
    """Make a requirement line parseable as a PEP 508 requirement.

    The options of a `requirements.txt` line, e.g. `--hash`, are removed and
    the forms that `pip` accepts, but PEP 508 does not, are rewritten.

    Args:
        line: {type}`str` the requirement line.

    Returns:
        {type}`str` the PEP 508 requirement.
    """
    spec = _strip_options(line)

    # The `@` of a direct URL is before the first `;`, which is either in the
    # URL or the start of the marker, so an `@` in a marker is not matched.
    if "@" not in spec.partition(";")[0]:
        return spec

    name, at, url = spec.partition("@")

    # PEP 508 does not allow a version for the direct URL requirements, but
    # `name==version @ url` has always been accepted here, so that the version
    # of the distribution is known.
    name, _, _ = name.partition("==")

    # The URL may have a `;`, e.g. for the URL parameters, so the marker
    # starts at the first `;` outside of the quotes that is followed by a
    # complete marker.
    quote = None
    for i, c in enumerate(url.elems()):
        if quote:
            if c == quote:
                quote = None
        elif c in ("\"", "'"):
            quote = c
        elif c == ";" and _is_marker(url[i + 1:]):
            # PEP 508 needs a whitespace between the URL and the marker, but
            # `name @ url; marker` is accepted by `pip` in the requirements
            # files.
            return name + at + url[:i].rstrip() + " ;" + url[i + 1:]

    return name + at + url.rstrip()

# The marker variables of PEP 508 and their aliases that `packaging` accepts.
_MARKER_VARIABLES = [
    "dependency_groups",
    "extra",
    "extras",
    "implementation_name",
    "implementation_version",
    "os.name",
    "os_name",
    "platform.machine",
    "platform.python_implementation",
    "platform.release",
    "platform.system",
    "platform.version",
    "platform_machine",
    "platform_python_implementation",
    "platform_release",
    "platform_system",
    "platform_version",
    "python_full_version",
    "python_implementation",
    "python_version",
    "sys.platform",
    "sys_platform",
]

# The longer operators are first, so that they are matched before their
# prefixes.
_MARKER_OPERATORS = ["===", "==", "!=", "<=", ">=", "~=", "<", ">"]

def _is_marker(text):
    """Check if the text is a complete PEP 508 marker.

    The marker parser of `pypackaging` fails on an invalid marker and the
    failure cannot be handled in Starlark, so this follows the same grammar
    to find the start of the marker without failing.

    Args:
        text: {type}`str` the text after a `;` of a direct URL.

    Returns:
        {type}`bool` whether the text is a marker.
    """
    tokens = _marker_tokens(text)
    if not tokens:
        return False

    # The expected next token: a value or `(` on the left side, an operator,
    # a value on the right side, or `and`, `or` or `)` after a comparison.
    expect = "lhs"
    depth = 0
    for kind, value in tokens:
        if expect == "lhs" and kind == "(":
            depth += 1
        elif expect == "lhs" and kind == "value":
            expect = "op"
        elif expect == "op" and kind == "op":
            expect = "rhs"
        elif expect == "op" and kind == "not":
            expect = "in"
        elif expect == "in" and kind == "op" and value == "in":
            expect = "rhs"
        elif expect == "rhs" and kind == "value":
            expect = "bool"
        elif expect == "bool" and kind == "bool":
            expect = "lhs"
        elif expect == "bool" and kind == ")" and depth > 0:
            depth -= 1
        else:
            return False

    return expect == "bool" and depth == 0

def _marker_tokens(text):
    """Split the text into the marker tokens.

    Args:
        text: {type}`str` the text to split.

    Returns:
        {type}`list[tuple[str, str]]` the kind and the value of the tokens, or
        `None` if the text has something that a marker cannot have.
    """
    tokens = []
    n = len(text)
    pos = 0
    for _ in range(n):
        if pos >= n:
            break
        c = text[pos]
        if c in (" ", "\t"):
            pos += 1
            continue

        if c in ("(", ")"):
            tokens.append((c, c))
            pos += 1
            continue

        if c in ("\"", "'"):
            end = text.find(c, pos + 1)
            if end < 0:
                return None
            tokens.append(("value", text[pos:end + 1]))
            pos = end + 1
            continue

        op = None
        for candidate in _MARKER_OPERATORS:
            if text.startswith(candidate, pos):
                op = candidate
                break
        if op:
            tokens.append(("op", op))
            pos += len(op)
            continue

        end = pos
        for i in range(pos, n):
            if not (text[i].isalnum() or text[i] in ("_", ".")):
                break
            end = i + 1
        word = text[pos:end]
        if word in ("and", "or"):
            tokens.append(("bool", word))
        elif word == "in":
            tokens.append(("op", word))
        elif word == "not":
            tokens.append(("not", word))
        elif word in _MARKER_VARIABLES:
            tokens.append(("value", word))
        else:
            return None
        pos = end

    return tokens

def _strip_options(line):
    """Remove the `requirements.txt` options, which are not a part of PEP 508.

    The options, e.g. `--hash=sha256:...` or `-C key=value`, start with a `-`
    that follows a whitespace. The quoted strings of the markers are skipped,
    because they may have such text as well.
    """
    if " -" not in line and "\t-" not in line:
        return line

    quote = None
    prev = ""
    for i, c in enumerate(line.elems()):
        if quote:
            if c == quote:
                quote = None
        elif c in ("\"", "'"):
            quote = c
        elif c == "-" and prev in (" ", "\t"):
            return line[:i]
        prev = c

    return line
