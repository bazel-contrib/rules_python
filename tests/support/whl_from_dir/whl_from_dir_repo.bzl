"""Creates a whl file from a directory tree.

Used to test wheels. Avoids checking in prebuilt files and their associated
security risks.
"""

load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility

def zip_dir(rctx, *, root, output, zip_script):
    """Zip the files under a directory without compression.

    It uses `zip` on PATH, or `zip_script` with powershell on Windows.

    Args:
        rctx: {type}`repository_ctx` the repository context.
        root: {type}`path` the directory whose files are put into the zip.
        output: {type}`path` the zip file to write.
        zip_script: {type}`path` the path of `zip.ps1`.
    """
    if repo_utils.get_platforms_os_name(rctx) == "windows":
        powershell_exe = rctx.which("powershell.exe") or rctx.which("powershell")
        if not powershell_exe:
            fail("powershell not found on PATH")

        repo_utils.execute_checked(
            rctx,
            op = "WhlFromDir",
            arguments = [
                powershell_exe,
                "-NoProfile",
                "-File",
                str(zip_script),
                str(output),
                str(root),
            ],
            # zip.ps1 handles relativizing paths.
        )
    else:
        repo_utils.execute_checked(
            rctx,
            # cd to root so zip recursively takes everything there.
            working_directory = str(root),
            op = "WhlFromDir",
            arguments = [
                "zip",
                "-0",  # Skip compressing
                "-X",  # Don't store file time or metadata
                str(output),
                "-r",
                ".",
            ],
        )

def _whl_from_dir_repo(rctx):
    root = rctx.path(rctx.attr.root).dirname
    rctx.watch_tree(root)

    zip_dir(
        rctx,
        root = root,
        output = rctx.path(rctx.attr.output),
        zip_script = rctx.path(rctx.attr._zip_script),
    )
    rctx.file("BUILD.bazel", 'exports_files(glob(["*"]))')

whl_from_dir_repo = repository_rule(
    implementation = _whl_from_dir_repo,
    attrs = {
        "output": attr.string(
            doc = """
Output file name to write. Should match the wheel filename format:
`pkg-version-pyversion-abi-platform.whl`. Typically a value like
`mypkg-1.0-any-none-any.whl` is whats used for testing.

For the full format, see
https://packaging.python.org/en/latest/specifications/binary-distribution-format/#file-name-convention
""",
        ),
        "root": attr.label(
            doc = """
A file whose directory will be put into the output wheel. All files
are included verbatim.
            """,
        ),
        "_zip_script": attr.label(
            default = "//tests/support/whl_from_dir:zip.ps1",
            allow_single_file = True,
        ),
    },
)
