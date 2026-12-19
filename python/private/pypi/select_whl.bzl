"Select a single wheel that fits the parameters of a target platform."

load(":parse_whl_name.bzl", "parse_whl_name")
load(":python_tag.bzl", "PY_TAG_GENERIC", "python_major_minor", "python_tag")

_ANDROID = "android"
_IOS = "ios"
_MANYLINUX = "manylinux"
_MACOSX = "macosx"
_MUSLLINUX = "musllinux"

# Taken from https://peps.python.org/pep-0600/
_LEGACY_ALIASES = {
    "manylinux1_i686": "manylinux_2_5_i686",
    "manylinux1_x86_64": "manylinux_2_5_x86_64",
    "manylinux2010_i686": "manylinux_2_12_i686",
    "manylinux2010_x86_64": "manylinux_2_12_x86_64",
    "manylinux2014_aarch64": "manylinux_2_17_aarch64",
    "manylinux2014_armv7l": "manylinux_2_17_armv7l",
    "manylinux2014_i686": "manylinux_2_17_i686",
    "manylinux2014_ppc64": "manylinux_2_17_ppc64",
    "manylinux2014_ppc64le": "manylinux_2_17_ppc64le",
    "manylinux2014_s390x": "manylinux_2_17_s390x",
    "manylinux2014_x86_64": "manylinux_2_17_x86_64",
}

# The newest version that a `*` matches, e.g. `manylinux_*_x86_64` is expanded
# like `manylinux_2_99_x86_64`. The values are far above the current releases
# (e.g. macOS 26, glibc 2.4x, Android API 36 and iOS 26), but they cap the
# number of expanded tags, which grows with each version. iOS uses the minor
# version 9, because pypackaging.bzl expands the older iOS major versions to
# the minor versions 9 to 0.
_ANY_VERSION = {
    # keep-sorted start
    _ANDROID: "99",
    _IOS: "40_9",
    _MACOSX: "99_0",
    _MANYLINUX: "2_99",
    _MUSLLINUX: "1_99",
    # keep-sorted end
}

def _value_priority(*, tag, values):
    keys = []
    for priority, wp in enumerate(values):
        if tag == wp:
            keys.append(priority)

    return max(keys) if keys else None

def _is_platform_tag_versioned(tag):
    return (
        tag.startswith(_ANDROID) or
        tag.startswith(_IOS) or
        tag.startswith(_MACOSX) or
        tag.startswith(_MANYLINUX) or
        tag.startswith(_MUSLLINUX)
    )

def _parse_platform_tags(tags):
    """A helper function that parses all of the platform tags.

    The main idea is to make this more robust and have better debug messages about which will
    is compatible and which is not with the target platform.
    """
    ret = []
    replacements = {}
    for tag in tags:
        tag = _LEGACY_ALIASES.get(tag, tag)

        if not _is_platform_tag_versioned(tag):
            ret.append(tag)
            continue

        want_os, sep, tail = tag.partition("_")
        if not sep:
            fail("could not parse the tag: {}".format(tag))

        want_major, _, tail = tail.partition("_")
        if want_major == "*":
            # the expected match is any version
            want_arch = tail
        elif want_os.startswith(_ANDROID):
            want_arch = tail
        else:
            # drop the minor version segment
            _, _, want_arch = tail.partition("_")

        placeholder = "{}_*_{}".format(want_os, want_arch)
        replacements[placeholder] = tag
        if placeholder in ret:
            ret.remove(placeholder)

        ret.append(placeholder)

    return [
        replacements.get(p, p)
        for p in ret
    ]

def _matched_platform_tags(tag, expand_platform_tag):
    """Returns the platform tags that a matcher matches, newest first.

    Only the platforms with the same architecture are kept, so that the user
    can give `universal2` and `arm64` matchers different priorities.

    Args:
        tag: {type}`str` a platform tag matcher, where the version may be `*`.
        expand_platform_tag: {type}`callable` see
            {obj}`whl_platform_priorities`.

    Returns:
        {type}`list[str]` the matched platform tags, newest first.
    """
    if not _is_platform_tag_versioned(tag):
        return [tag]

    os, _, tail = tag.partition("_")
    version, _, arch = tail.partition("_")
    if version == "*":
        version = _ANY_VERSION[os]
    elif os != _ANDROID:
        minor, _, arch = arch.partition("_")
        version = "{}_{}".format(version, minor)

    requested = "{}_{}_{}".format(os, version, arch)
    ret = [requested]
    for platform in expand_platform_tag(requested):
        # The `linux_<arch>` wheels are only selected if the user lists the
        # `linux_<arch>` platform tag, as before.
        if platform == requested or platform.startswith("linux_"):
            continue
        if platform.endswith("_" + arch):
            ret.append(platform)

    return ret

def whl_platform_priorities(
        *,
        whl_platform_tags,
        expand_platform_tag,
        whl_platform_version_preference = "mvs"):
    """Returns the priority of each platform tag that the matchers match.

    This is computed once per target platform, because expanding the
    versioned matchers is too slow to do for each package.

    Args:
        whl_platform_tags: {type}`list[str]` The whl platform tags to select
            from. The preference is for wheels that match values appearing
            later in the list. A versioned platform tag (e.g.
            `manylinux_2_17_x86_64`) matches that version and the older
            compatible ones, and `*` in place of the version (e.g.
            `manylinux_*_x86_64`) matches any version up to the ones in
            `_ANY_VERSION`. This allows us to pass the same filtering
            parameters when selecting all of the whl dependencies irrespective
            of what actual platform tags they contain.
        expand_platform_tag: {type}`callable` returns the platform tags that
            are compatible with a versioned platform tag, newest first, e.g.
            {obj}`expand_platform_tag`. It is passed in, because
            `@pypackaging.bzl` cannot be loaded here.
        whl_platform_version_preference: {type}`str` which of the platform
            versions that a `whl_platform_tags` value matches to prefer,
            `mvs` (the oldest) or `latest`. E.g. if `manylinux_2_17` and
            `manylinux_2_5` wheels are both compatible, `mvs` selects
            `manylinux_2_5`.

    Returns:
        {type}`dict[str, tuple[int, int]]` the priority of each platform tag,
        higher is better.
    """
    if whl_platform_version_preference not in ("mvs", "latest"):
        fail((
            "unknown whl_platform_version_preference '{}', expected " +
            "'mvs' or 'latest'"
        ).format(whl_platform_version_preference))

    prefer_newest = whl_platform_version_preference == "latest"
    ret = {}
    for priority, matcher in enumerate(_parse_platform_tags(whl_platform_tags)):
        matched = _matched_platform_tags(matcher, expand_platform_tag)
        for i, platform in enumerate(matched):
            value = (priority, -i if prefer_newest else i)
            if platform not in ret or value > ret[platform]:
                ret[platform] = value

    return ret

def _python_tag_priority(*, tag, implementation, py_version):
    if tag.startswith(PY_TAG_GENERIC):
        ver_str = tag[len(PY_TAG_GENERIC):]
    elif tag.startswith(implementation):
        ver_str = tag[len(implementation):]
    else:
        return None

    if not ver_str.isdigit():
        return None

    # The minor is 0 if the tag only has the major version, e.g. `py3`
    ver = (int(ver_str[0]), int(ver_str[1:] or "0"))
    if ver[0] != py_version[0] or ver > py_version:
        return None

    return (
        tag.startswith(implementation),
        ver,
    )

def _candidates_by_priority(
        *,
        whls,
        implementation_name,
        python_version,
        whl_abi_tags,
        platform_priorities,
        logger):
    """Calculate the priority of each wheel

    Returns:
        A dictionary where keys are priority tuples which allows us to sort and pick the
        last item.
    """
    major, minor = python_major_minor(python_version)
    py_version = (major, minor or 0)
    implementation = python_tag(implementation_name)

    ret = {}
    for whl in whls:
        parsed = parse_whl_name(whl.filename)
        priority = None

        # See https://packaging.python.org/en/latest/specifications/platform-compatibility-tags/#compressed-tag-sets
        for platform in parsed.platform_tag.split("."):
            platform = platform_priorities.get(platform)
            if platform == None:
                logger.debug(lambda: (
                    "The platform_tag in '{}' does not match the " +
                    "given platform tags"
                ).format(
                    whl.filename,
                ))
                continue

            for py in parsed.python_tag.split("."):
                py = _python_tag_priority(
                    tag = py,
                    implementation = implementation,
                    py_version = py_version,
                )
                if py == None:
                    logger.debug(lambda: "The python_tag in '{}' does not match implementation or version: {} {}".format(
                        whl.filename,
                        implementation,
                        python_version,
                    ))
                    continue

                for abi in parsed.abi_tag.split("."):
                    abi = _value_priority(
                        tag = abi,
                        values = whl_abi_tags,
                    )
                    if abi == None:
                        logger.debug(lambda: "The abi_tag in '{}' does not match given list: {}".format(
                            whl.filename,
                            whl_abi_tags,
                        ))
                        continue

                    # 1. Prefer platform wheels
                    # 2. Then prefer implementation/python version
                    # 3. Then prefer more specific ABI wheels
                    candidate = (platform, py, abi)
                    priority = priority or candidate
                    if candidate > priority:
                        priority = candidate

        if priority == None:
            logger.debug(lambda: "The whl '{}' is incompatible".format(
                whl.filename,
            ))
            continue

        ret[priority] = whl

    return ret

def select_whl(
        *,
        whls,
        python_version,
        platform_priorities,
        whl_abi_tags,
        implementation_name = "cpython",
        limit = 1,
        logger):
    """Select a whl that is the most suitable for the given platform.

    Args:
        whls: {type}`list[struct]` a list of candidates which have a `filename`
            attribute containing the `whl` filename.
        python_version: {type}`str` the target python version.
        implementation_name: {type}`str` the `implementation_name` from the target_platform env.
        whl_abi_tags: {type}`list[str]` The whl abi tags to select from. The preference is
            for wheels that have ABI values appearing later in the `whl_abi_tags` list.
        platform_priorities: {type}`dict[str, tuple[int, int]]` the
            priorities of the platform tags, as returned by
            {obj}`whl_platform_priorities`.
        limit: {type}`int` number of wheels to return. Defaults to 1.
        logger: {type}`struct` the logger instance.

    Returns:
        {type}`list[struct] | struct | None`, a single struct from the `whls` input
            argument or `None` if a match is not found. If the `limit` is greater than
            one, then we will return a list.
    """
    candidates = _candidates_by_priority(
        whls = whls,
        implementation_name = implementation_name,
        python_version = python_version,
        whl_abi_tags = whl_abi_tags,
        platform_priorities = platform_priorities,
        logger = logger,
    )

    if not candidates:
        return None

    res = [i[1] for i in sorted(candidates.items())]
    logger.debug(lambda: "Sorted candidates:\n{}".format(
        "\n".join([c.filename for c in res]),
    ))

    return res[-1] if limit == 1 else res[-limit:]
