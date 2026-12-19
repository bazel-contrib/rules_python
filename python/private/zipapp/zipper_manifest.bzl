"""Helpers to write the manifest entries of the zipapp zipper."""

def zipper_is_symlink(file):
    """Tell the zipper whether a file is a declared symlink.

    Args:
        file: {type}`File` the file to check.

    Returns:
        {type}`str` `"1"` for a declared symlink, `"0"` for a regular file
        and `"-1"` when Bazel does not tell, so the zipper checks the path.
    """
    if hasattr(file, "is_symlink"):
        return str(int(file.is_symlink))
    else:
        return "-1"

def map_zip_empty_filenames(list_paths_cb):
    """Map the empty runfiles to `rf-empty` entries.

    Args:
        list_paths_cb: {type}`callable` returns the `runfiles.empty_filenames`
            depset; it is called lazily, because accessing the field
            flattens the runfiles.

    Returns:
        {type}`list[str]` the manifest entries.
    """
    return ["rf-empty|" + path for path in list_paths_cb().to_list()]

def map_zip_runfiles(file):
    """Map a runfiles file to an `rf-file` entry.

    Args:
        file: {type}`File` the file in the runfiles.

    Returns:
        {type}`str` the manifest entry.
    """

    # NOTE: Use "+" for performance
    return "rf-file|" + zipper_is_symlink(file) + "|" + file.short_path + "|" + file.path
