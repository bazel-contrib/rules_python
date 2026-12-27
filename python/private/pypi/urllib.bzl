"""Utilities for getting an absolute URL from index_url and the URL we find on PyPI index."""

load("//python/private:envsubst.bzl", _envsubst = "envsubst")

def _get_root_directory(url):
    scheme_end = url.find("://")
    if scheme_end == -1:
        fail("Invalid URL format: '{}'".format(url))

    scheme = url[:scheme_end]
    host_end = url.find("/", scheme_end + 3)
    if host_end == -1:
        host_end = len(url)
    host = url[scheme_end + 3:host_end]

    return "{}://{}".format(scheme, host)

def _is_downloadable(url):
    """Checks if the URL would be accepted by the Bazel downloader.

    This is based on Bazel's HttpUtils::isUrlSupportedByDownloader
    """
    return url.startswith("http://") or url.startswith("https://") or url.startswith("file://")

def _absolute_url(index_url, candidate):
    """Convert into an absolute URL.

    Args:
        index_url: The index URL where the file has been found.
        candidate: The candidate URL which may be not absolute.

    Returns:
        An absolute URL
    """
    if candidate == "":
        return candidate

    if _is_downloadable(candidate):
        return candidate

    if candidate.startswith("/"):
        # absolute path
        root_directory = _get_root_directory(index_url)
        return "{}{}".format(root_directory, candidate)

    # The up-references are removed by the caller
    return "{}/{}".format(index_url.rstrip("/"), candidate)

def _with_envsubst(url, envsubst = None, getenv = None):
    if not url or not envsubst or not getenv:
        return url

    return _envsubst(url, envsubst, getenv)

def _split_path(url):
    """Split a URL before its query or fragment.

    Args:
        url: {type}`str` the URL.

    Returns:
        A tuple of the URL up to the end of the path and the rest.
    """
    path = url.partition("#")[0].partition("?")[0]
    return path, url[len(path):]

def _strip_empty_path_segments(url):
    """Removes empty path segments from a URL. Does nothing for urls with no scheme.

    Public only for testing.

    Args:
        url: The url to remove empty path segments from

    Returns:
        The url with empty path segments removed and any trailing slash preserved.
        If the url had no scheme it is returned unchanged. The query and the
        fragment are kept as is.
    """
    url, suffix = _split_path(url)
    sep = "://"
    scheme, _, rest = url.partition(sep)
    if scheme.lower() == "file" and rest.startswith("/"):
        sep = sep + "/"
        rest = rest[1:]

    if rest == "":
        return url + suffix
    stripped = "/".join([p for p in rest.split("/") if p])
    if url.endswith("/"):
        return "{}{}{}/{}".format(scheme, sep, stripped, suffix)
    else:
        return "{}{}{}{}".format(scheme, sep, stripped, suffix)

def _remove_dot_segments(url):
    """Remove the `.` and `..` path segments of an absolute URL.

    Args:
        url: {type}`str` the URL. Its query and fragment are kept as is.

    Returns:
        {type}`str` the URL without the dot segments.
    """
    path, suffix = _split_path(url)
    scheme, sep, rest = path.partition("://")
    if not sep or "/." not in rest:
        return url

    host, slash, path = rest.partition("/")
    segments = []
    for segment in path.split("/"):
        if segment == "..":
            if segments:
                segments.pop()
        elif segment != ".":
            segments.append(segment)
    if path.endswith(("/.", "/..")) or path in (".", ".."):
        # The last segment is a directory.
        segments.append("")
    return "".join([
        scheme,
        sep,
        host,
        slash,
        "/".join(segments),
        suffix,
    ])

def _resolved_absolute_url(
        index_url,
        candidate,
        *,
        envsubst = None,
        getenv = None):
    # The env vars are substituted first, because the relative candidates can
    # only be resolved against the actual URL and not against its template,
    # e.g. `${INDEX_URL:-https://pypi.org/simple}`.
    url = _absolute_url(
        _with_envsubst(index_url, envsubst, getenv),
        _with_envsubst(candidate, envsubst, getenv),
    )

    # The URLs of a template extra index have dot segments, see
    # `simpleapi_download`. The empty path segments are stripped first,
    # because each `..` must remove a segment that is not empty.
    return _remove_dot_segments(_strip_empty_path_segments(url))

def _redact_userinfo(text):
    """Redact the user info, e.g. credentials, of the URLs in a string.

    Args:
        text: {type}`str` a URL or a string containing URLs, e.g. a
            requirement line.

    Returns:
        {type}`str` the text with `user:password@` and `user@` in the
        authority of each URL replaced with `***@`.
    """
    parts = text.split("://")
    redacted = [parts[0]]
    for part in parts[1:]:
        end = len(part)
        for sep in ["/", "?", "#", " "]:
            idx = part.find(sep)
            if idx != -1 and idx < end:
                end = idx
        _, at, host = part[:end].rpartition("@")
        if at:
            redacted.append("***@" + host + part[end:])
        else:
            redacted.append(part)

    return "://".join(redacted)

urllib = struct(
    is_absolute = _is_downloadable,
    absolute_url = _resolved_absolute_url,
    redact_userinfo = _redact_userinfo,
    remove_dot_segments = _remove_dot_segments,
    strip_empty_path_segments = _strip_empty_path_segments,
)
