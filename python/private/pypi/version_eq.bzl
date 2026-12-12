"""Compare versions like the PEP 440 `==` operator."""

load("@pypackaging.bzl", "pypackaging")

def version_eq(version, want):
    """Tell if a version is equal to the wanted one.

    The versions are compared with the PEP 440 `==` semantics, so `1.2.0`
    and `1.2.0+local` are equal to the wanted `1.2`. Versions that are not
    valid are compared as strings.

    Args:
        version: {type}`str` the version to check, e.g. of a wheel.
        want: {type}`str` the wanted version; the local version segment of
            `version` is ignored if it does not have one.

    Returns:
        {type}`bool` whether the versions are equal.
    """
    if want == version:
        return True

    parsed = pypackaging.version.try_parse(version)
    parsed_want = pypackaging.version.try_parse(want)
    if not parsed or not parsed_want:
        return False

    if parsed_want.local == None:
        return pypackaging.version.get_public_key(parsed) == parsed_want.key
    return parsed.key == parsed_want.key
