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

def to_pep508(line):
    """Make a requirement line parseable as a PEP 508 requirement.

    The options of a `requirements.txt` line, e.g. `--hash`, are removed and
    the forms that `pip` accepts, but PEP 508 does not, are rewritten.

    Args:
        line: {type}`str` the requirement line.

    Returns:
        {type}`str` the PEP 508 requirement.
    """

    # The `@` of a direct URL precedes any `;` or whitespace-prefixed option,
    # so `@` in a marker or option is not treated as a direct URL.
    name, at, url = line.partition("@")
    if not _is_direct_url_prefix(name, at):
        return _strip_options(line)

    # PEP 508 does not allow a version for the direct URL requirements, but
    # `name==version @ url` has always been accepted here, so that the version
    # of the distribution is known.
    name, _, _ = name.partition("==")
    parts = _scan_direct_url(url)
    if parts.marker_start != None:
        marker = url[parts.marker_start:parts.options_start]

        # PEP 508 needs a whitespace between the URL and the marker,
        # but `name @ url; marker` is accepted by `pip` in the
        # requirements files.
        return name + at + url[:parts.url_end].rstrip() + " ;" + marker

    return name + at + url[:parts.url_end].rstrip()

def _is_direct_url_prefix(name, at):
    """Return whether the prefix before `@` introduces a direct URL.

    Args:
        name: {type}`str` text before the first `@`.
        at: {type}`str` the `@` separator, or empty string if absent.

    Returns:
        {type}`bool` True if `@` starts a direct URL requirement.
    """
    if not at:
        return False
    if ";" in name:
        return False
    if " -" in name or "\t-" in name:
        return False
    return True

def _scan_direct_url(url):
    """Locate the URL, marker, and options boundaries after `@`.

    The URL may contain `;` (e.g. for URL parameters) and apostrophes, and
    cannot contain unencoded whitespace. Quotes are not tracked across the URL;
    a `;` starts a marker only when a complete PEP 508 marker follows, and
    options start at the first whitespace-prefixed `-` before a marker or after
    a marker outside quoted strings.

    Args:
        url: {type}`str` text after the first `@` of a direct URL requirement.

    Returns:
        {type}`struct` with split indices into `url`.
    """
    prev = ""
    for i, c in enumerate(url.elems()):
        if c == "-" and prev in (" ", "\t"):
            return struct(
                # int: index where the URL ends before options.
                url_end = i,
                # int | None: index after `;` if a marker exists.
                marker_start = None,
                # int: index where requirements.txt options start.
                options_start = i,
            )
        prev = c
        if c != ";":
            continue
        options_start = _options_start(url, i + 1)
        if _is_marker(url[i + 1:options_start]):
            return struct(
                # int: index of the `;` ending the URL.
                url_end = i,
                # int | None: index after `;` where the marker starts.
                marker_start = i + 1,
                # int: index where requirements.txt options start.
                options_start = options_start,
            )

    return struct(
        # int: full URL length when no marker or options are present.
        url_end = len(url),
        # int | None: index after `;` if a marker exists.
        marker_start = None,
        # int: full URL length when no options are present.
        options_start = len(url),
    )

def _is_marker(text):
    """Check if the text is a complete PEP 508 marker.

    Args:
        text: {type}`str` the text after a `;` of a direct URL.

    Returns:
        {type}`bool` whether the text is a marker. The empty text is not.
    """

    # `try_parse` returns `[]` for an empty or a whitespace-only text and
    # `None` for an invalid marker.
    return bool(pypackaging.markers.try_parse(text))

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

    name, at, url = line.partition("@")
    if _is_direct_url_prefix(name, at):
        parts = _scan_direct_url(url)
        end = len(name) + len(at) + parts.options_start
        return line[:end], line[end:]

    end = _options_start(line, 0)
    return line[:end], line[end:]

def _options_start(line, start):
    """Return where the options start, skipping the quoted marker strings.

    Args:
        line: {type}`str` the requirement line.
        start: {type}`int` the position to start the search at.

    Returns:
        {type}`int` the position of the options, or the length of the line.
    """
    quote = None
    prev = ""
    for i in range(start, len(line)):
        c = line[i]
        if quote:
            if c == quote:
                quote = None
        elif c in ("\"", "'"):
            quote = c
        elif c == "-" and prev in (" ", "\t"):
            return i
        prev = c

    return len(line)

def _strip_options(line):
    """Remove the `requirements.txt` options, which are not a part of PEP 508.

    Args:
        line: {type}`str` the requirement line.

    Returns:
        {type}`str` the line without the options.
    """
    spec, _ = split_options(line)
    return spec
