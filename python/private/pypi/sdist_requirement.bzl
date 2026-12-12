"""Build an sdist that is downloaded by Bazel from a direct reference."""

# The characters of a `name[extra1,extra2]` requirement head.
_NAME_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-[], "

# The characters of a path that have a meaning in a URL or in a requirement
# line. The `%` has to be the first one, so that the `%` of the other escapes
# is not escaped again.
_PATH_ESCAPES = [
    ("%", "%25"),
    (" ", "%20"),
    ("#", "%23"),
    ("?", "%3F"),
    (";", "%3B"),
]

def local_sdist_requirement(requirement, path):
    """Point a direct reference requirement to the downloaded sdist.

    `pip` fetches the URL of a `name @ <url>` requirement itself and ignores
    `--find-links`, so the file that Bazel has downloaded would not be used:
    the archive would be downloaded twice and without the Bazel downloader
    configuration, e.g. the credential helpers.

    Args:
        requirement: {type}`str` the requirement line, e.g.
            `foo[extra] @ https://example.org/foo.tar.gz#subdirectory=dir --hash=sha256:deadbeef`.
        path: {type}`str` the absolute path of the downloaded sdist.

    Returns:
        {type}`str` the requirement line with the URL replaced by the
        `file://` URL of the sdist, where the fragment (e.g. the
        `subdirectory`) and the hashes are kept. The requirement is returned
        as is if it is not a direct reference, e.g. `foo==1.0`.
    """
    head, sep, rest = requirement.partition("@")
    if not sep or not head.strip():
        return requirement

    for char in head.elems():
        if char not in _NAME_CHARS:
            # e.g. the `@` is in an option of a `foo==1.0` requirement.
            return requirement

    url, _, options = rest.strip().partition(" ")
    _, has_fragment, fragment = url.partition("#")

    path = path.replace("\\", "/")
    for char, escape in _PATH_ESCAPES:
        path = path.replace(char, escape)
    if not path.startswith("/"):
        # e.g. `C:/foo` on Windows
        path = "/" + path

    parts = ["{} @ file://{}".format(head.strip(), path)]
    if has_fragment:
        parts.append("#" + fragment)
    if options.strip():
        parts.append(" " + options.strip())
    return "".join(parts)
