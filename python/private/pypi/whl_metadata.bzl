"""A simple function to find the METADATA file and parse it"""

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":pep508_requirement.bzl", "to_pep508")

_NAME = "Name: "
_PROVIDES_EXTRA = "Provides-Extra: "
_REQUIRES_DIST = "Requires-Dist: "
_VERSION = "Version: "

def whl_metadata(*, install_dir, read_fn, logger):
    """Find and parse the METADATA file in the extracted whl contents dir.

    Args:
        install_dir: {type}`path` location where the wheel has been extracted.
        read_fn: the function used to read files.
        logger: the function used to log failures.

    Returns:
        A struct with parsed values:
        * `name`: {type}`str` the name of the wheel.
        * `version`: {type}`str` the version of the wheel.
        * `requires_dist`: {type}`list[str]` the list of requirements.
        * `provides_extra`: {type}`list[str]` declared `Provides-Extra` entries
          followed by sorted, normalized extras inferred from `extra ==`
          comparisons in `Requires-Dist` markers.
    """
    metadata_file = find_whl_metadata(install_dir = install_dir, logger = logger)
    contents = read_fn(metadata_file)

    result = parse_whl_metadata(contents)

    if not (result.name and result.version):
        logger.fail("Failed to parse the wheel METADATA file:\n{}\n{}\n{}".format(
            80 * "=",
            contents.rstrip("\n"),
            80 * "=",
        ))
        return None

    return result

def parse_whl_metadata(contents):
    """Parse .whl METADATA file

    Args:
        contents: {type}`str` the contents of the file.

    Returns:
        A struct with parsed values:
        * `name`: {type}`str` the name of the wheel.
        * `version`: {type}`str` the version of the wheel.
        * `requires_dist`: {type}`list[str]` the list of requirements.
        * `provides_extra`: {type}`list[str]` declared `Provides-Extra` entries
          followed by sorted, normalized extras inferred from `extra ==`
          comparisons in `Requires-Dist` markers.
    """
    parsed = {
        "name": "",
        "provides_extra": [],
        "requires_dist": [],
        "version": "",
    }
    for line in contents.strip().splitlines():
        if not line:
            # Stop parsing on first empty line, which marks the end of the
            # headers containing the metadata.
            break

        if line.startswith(_NAME):
            _, _, value = line.partition(_NAME)
            parsed["name"] = value.strip()
        elif line.startswith(_VERSION):
            _, _, value = line.partition(_VERSION)
            parsed["version"] = value.strip()
        elif line.startswith(_REQUIRES_DIST):
            _, _, value = line.partition(_REQUIRES_DIST)
            parsed["requires_dist"].append(value.strip())
        elif line.startswith(_PROVIDES_EXTRA):
            _, _, value = line.partition(_PROVIDES_EXTRA)
            parsed["provides_extra"].append(value.strip())

    declared = {normalize_name(e): None for e in parsed["provides_extra"]}
    return struct(
        # str: wheel distribution name from `Name`.
        name = parsed["name"],
        # list[str]: declared `Provides-Extra` values followed by sorted,
        # normalized extras inferred from `Requires-Dist` markers (old metadata
        # versions omit `Provides-Extra`).
        provides_extra = parsed["provides_extra"] + [
            extra
            for extra in _extras_in_markers(parsed["requires_dist"])
            if extra not in declared
        ],
        # list[str]: raw `Requires-Dist` header values.
        requires_dist = parsed["requires_dist"],
        # str: wheel distribution version from `Version`.
        version = parsed["version"],
    )

def _extras_in_markers(requires_dist):
    """Return the normalized extras that the markers compare `extra` to.

    Args:
        requires_dist: {type}`list[str]` raw `Requires-Dist` header values.

    Returns:
        {type}`list[str]` sorted, unique, non-empty normalized extra names.
    """
    extras = {}
    for line in requires_dist:
        if "extra" not in line:
            continue

        marker = pypackaging.requirements.parse(to_pep508(line)).marker
        if not marker:
            continue

        # Walk the nested groups without recursion.
        nodes = [marker]
        for _ in range(len(line)):
            if not nodes:
                break
            node = nodes.pop()
            if types.is_list(node):
                nodes.extend(node)
                continue
            if not types.is_tuple(node):
                continue

            lhs, op, rhs = node
            if op != "==":
                continue

            name = _extra_from_comparison(lhs, rhs)

            # `extra == ""` is the package without extras.
            if name:
                extras[normalize_name(name)] = None

    return sorted(extras)

def _extra_from_comparison(lhs, rhs):
    """Return the string extra name if a comparison tests `extra` against one.

    Args:
        lhs: marker AST operand struct with `type` and `value` fields.
        rhs: marker AST operand struct with `type` and `value` fields.

    Returns:
        {type}`str` the compared extra name, or `""` when neither side compares
        the `extra` variable to a string literal.
    """
    for var, literal in ((lhs, rhs), (rhs, lhs)):
        if var.type != "variable":
            continue
        if var.value != "extra":
            continue
        if literal.type != "string":
            continue
        return literal.value
    return ""

def find_whl_metadata(*, install_dir, logger):
    """Find the whl METADATA file in the install_dir.

    Args:
        install_dir: {type}`path` location where the wheel has been extracted.
        logger: the function used to log failures.

    Returns:
        {type}`path` The path to the METADATA file.
    """
    dist_info = None
    for maybe_dist_info in install_dir.readdir():
        # first find the ".dist-info" folder
        if not (maybe_dist_info.is_dir and maybe_dist_info.basename.endswith(".dist-info")):
            continue

        dist_info = maybe_dist_info
        metadata_file = dist_info.get_child("METADATA")

        if metadata_file.exists:
            return metadata_file

        break

    if dist_info:
        logger.fail("The METADATA file for the wheel could not be found in '{}/{}'".format(install_dir.basename, dist_info.basename))
    else:
        logger.fail("The '*.dist-info' directory could not be found in '{}'".format(install_dir.basename))
    return None

def parse_entry_points(contents):
    """Parses entry_points.txt contents and returns console_scripts and gui_scripts entries.

    Args:
        contents: {type}`str` The contents of the entry_points.txt file.

    Returns:
        {type}`dict[str, dict]` A dict keyed by the original entry point name.
    """
    entries = {}
    seen_lower_names = {}
    current_group = None
    current_group_lower = None
    for line in contents.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            current_group = line[1:-1].strip()
            current_group_lower = current_group.lower()
            continue

        if current_group_lower in ("console_scripts", "gui_scripts"):
            name, _, ref = line.partition("=")
            name = name.strip()

            # Names are case-insensitive.
            # See https://packaging.python.org/en/latest/specifications/entry-points/#data-model
            # Entry points must be unique for a given name because they turn
            # into files and may be on a case-insensitive file system.
            lower_name = name.lower()
            if lower_name in seen_lower_names:
                continue
            seen_lower_names[lower_name] = True

            # remove inline comments
            ref, _, _ = ref.partition("#")
            ref = ref.strip()

            extras = ""
            if "[" in ref and ref.endswith("]"):
                ref, _, extras_part = ref.partition("[")
                extras = extras_part[:-1].strip()
                ref = ref.strip()

            module, _, attribute = ref.partition(":")
            entries[name] = {
                "attribute": attribute.strip(),
                "extras": extras,
                "group": current_group,
                "module": module.strip(),
                "name": name,
            }
    return entries
