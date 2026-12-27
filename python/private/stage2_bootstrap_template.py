# This is a "stage 2" bootstrap. We can assume we've running under the desired
# interpreter, with some of the basic interpreter options/envvars set.
# However, more setup is required to make the app's real main file runnable.

import sys

# By default the Python interpreter prepends the directory containing this
# script (following symlinks) to the import path. This is the cause of #9239,
# and is a special case of #7091.
#
# Python 3.11 introduced an PYTHONSAFEPATH (-P) option that disables this
# behaviour, which we set in the stage 1 bootstrap. Isolated mode (-I) also
# disables it, including on older interpreters without safe_path.
# So the prepended entry needs to be removed only if the above option is either
# unset or not supported by the interpreter.
# NOTE: This can be removed when Python 3.10 and below is no longer supported
if (
    not getattr(sys.flags, "safe_path", False)
    and not getattr(sys.flags, "isolated", False)
    and sys.path
):
    del sys.path[0]

import contextlib
import os
import re
import runpy
import types
import uuid
import warnings
from functools import cache

# ===== Template substitutions start =====
# We just put them in one place so its easy to tell which are used.

# Runfiles-root-relative path to the main Python source file.
# Empty if MAIN_MODULE is used
MAIN_PATH = "%main%"

# Module name to execute. Empty if MAIN is used.
MAIN_MODULE = "%main_module%"

# runfiles-root relative path to the root of the venv
VENV_ROOT = "%venv_root%"

# venv-relative path to the expected location of the binary's site-packages
# directory.
# Only set when the toolchain doesn't support the build-time venv. Empty
# string otherwise.
VENV_SITE_PACKAGES = "%venv_rel_site_packages%"

# Whether we should generate coverage data.
# string, 1 or 0
COVERAGE_INSTRUMENTED = "%coverage_instrumented%" == "1"

# Colon-delimited `File.short_path` values of the `.coveragerc` files to merge,
# in order.
_COVERAGE_RCFILES = "%coverage_rcfiles%"

# The name of the main repository in the runfiles.
_WORKSPACE_NAME = "%workspace_name%"

# runfiles-root-relative path to a file with the `TARGET` and `STAMPED` lines
# of the build data.
# It uses forward slashes, so must be converted for proper usage on Windows.
BUILD_DATA_FILE = "%build_data_file%"

# runfiles-root-relative paths to Bazel's volatile and stable workspace status
# files. Empty if the binary isn't stamped.
# They use forward slashes, so must be converted for proper usage on Windows.
_VOLATILE_STATUS_FILE = "%volatile_status_file%"
_STABLE_STATUS_FILE = "%stable_status_file%"

# ===== Template substitutions end =====

# The `(section, option)` pairs that are lists in `coverage.py` and are combined
# when merging `.coveragerc` files instead of being overridden.
_COVERAGE_LIST_OPTIONS = frozenset(
    {
        # keep-sorted start
        ("report", "contexts"),
        ("report", "exclude_also"),
        ("report", "exclude_lines"),
        ("report", "include"),
        ("report", "omit"),
        ("report", "partial_also"),
        ("report", "partial_branches"),
        ("report", "partial_branches_always"),
        ("run", "concurrency"),
        ("run", "debug"),
        ("run", "disable_warnings"),
        ("run", "include"),
        ("run", "omit"),
        ("run", "patch"),
        ("run", "plugins"),
        ("run", "source_dirs"),
        ("run", "source_pkgs"),
        # keep-sorted end
    }
)

IS_WINDOWS = os.name == "nt"
IS_VERBOSE = bool(os.environ.get("RULES_PYTHON_BOOTSTRAP_VERBOSE"))

# Windows APIs can be picky about slashes depending on the context,
# so convert to backslashes to avoid any issues.
# Related: some logic checks path strings, which needs uniform separators.
if IS_WINDOWS:

    def norm_slashes(s):
        return s.replace("/", "\\")

    MAIN_PATH = norm_slashes(MAIN_PATH)
    VENV_ROOT = norm_slashes(VENV_ROOT)
    VENV_SITE_PACKAGES = norm_slashes(VENV_SITE_PACKAGES)
    BUILD_DATA_FILE = norm_slashes(BUILD_DATA_FILE)
    _VOLATILE_STATUS_FILE = norm_slashes(_VOLATILE_STATUS_FILE)
    _STABLE_STATUS_FILE = norm_slashes(_STABLE_STATUS_FILE)


def _read_runfile(rf, rlocation_path):
    """Reads a runfile as text.

    Args:
        rf: The `Runfiles` object to resolve the path with.
        rlocation_path: Runfiles-root-relative path of the file.

    Returns:
        The content of the file, decoded as UTF-8 without a leading BOM.
    """
    path = rf.Rlocation(rlocation_path)
    if IS_WINDOWS:
        path = os.path.normpath(path)
    try:
        # Use utf-8-sig to handle Windows BOM
        with open(path, encoding="utf-8-sig") as fp:
            return fp.read()
    except Exception as exc:
        if hasattr(exc, "add_note"):
            exc.add_note(f"runfiles lookup path: {rlocation_path}")
            exc.add_note(f"exists: {os.path.exists(path)}")
            can_read = os.access(path, os.R_OK)
            exc.add_note(f"readable: {can_read}")
        raise


class BazelBinaryInfoModule(types.ModuleType):
    BUILD_DATA_FILE = BUILD_DATA_FILE

    @cache
    def get_build_data(self):
        """Returns a string of the raw build data.

        The build data consists of the lines of the build data file followed by
        the lines of the volatile and the stable workspace status files, if the
        binary is stamped.
        """
        try:
            import bazel_runfiles
        except ImportError:
            # Fallback for older PyPI `bazel-runfiles` wheels that only provide
            # `runfiles`.
            import runfiles as bazel_runfiles
        rf = bazel_runfiles.Create()
        parts = []

        # The status file paths are module globals on purpose: only
        # `BUILD_DATA_FILE` is part of the `bazel_binary_info` module.
        for rlocation_path in (
            self.BUILD_DATA_FILE,
            _VOLATILE_STATUS_FILE,
            _STABLE_STATUS_FILE,
        ):
            if not rlocation_path:
                continue
            content = _read_runfile(rf, rlocation_path)
            if content and not content.endswith("\n"):
                content += "\n"
            parts.append(content)
        return "".join(parts)


sys.modules["bazel_binary_info"] = BazelBinaryInfoModule("bazel_binary_info")


def get_windows_path_with_unc_prefix(path):
    path = path.strip()

    # No need to add prefix for non-Windows platforms.
    if not IS_WINDOWS or sys.version_info[0] < 3:
        return path

    # import sysconfig only now to maintain python 2.6 compatibility
    import sysconfig

    if sysconfig.get_platform() == "mingw":
        return path

    unicode_prefix = "\\\\?\\"
    if path.startswith(unicode_prefix):
        return path

    # os.path.abspath returns a normalized absolute path
    path = os.path.abspath(path)
    # Only add the prefix when it's needed, so that other paths, e.g. __file__,
    # are unchanged: the prefix turns off normalization, e.g. of "..". 248 is
    # the limit for directories.
    if len(path) < 248 or _long_paths_enabled():
        return path
    if path.startswith("\\\\"):
        return unicode_prefix + "UNC\\" + path[2:]
    return unicode_prefix + path


@cache
def _long_paths_enabled():
    """Returns whether LongPathsEnabled is set, which is off by default."""
    # Read the registry instead of calling RtlAreLongPathsEnabled() through
    # ctypes. ctypes needs to load _ctypes.pyd, and LongPathsEnabled doesn't
    # apply to loading DLLs, so the import fails when Python itself is under
    # a long path, e.g. in runfiles. winreg is built in, so it always works.
    # python.exe opts in to long paths, so the registry value is enough.
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Control\FileSystem",
        ) as key:
            return bool(winreg.QueryValueEx(key, "LongPathsEnabled")[0])
    except (ImportError, OSError):
        return False


def print_verbose(*args, mapping=None, values=None):
    if not IS_VERBOSE:
        return
    if mapping is not None:
        for key, value in sorted((mapping or {}).items()):
            print(
                "bootstrap: stage 2:",
                *args,
                f"{key}={value!r}",
                file=sys.stderr,
                flush=True,
            )
    elif values is not None:
        for i, v in enumerate(values):
            print(
                "bootstrap: stage 2:",
                *args,
                f"[{i}] {v!r}",
                file=sys.stderr,
                flush=True,
            )
    else:
        print("bootstrap: stage 2:", *args, file=sys.stderr, flush=True)


def print_verbose_coverage(*args):
    """Print output if VERBOSE_COVERAGE is non-empty in the environment."""
    if is_verbose_coverage():
        print("bootstrap: stage 2: coverage:", *args, file=sys.stderr, flush=True)


def is_verbose_coverage():
    """Returns True if VERBOSE_COVERAGE is non-empty in the environment."""
    return os.environ.get("VERBOSE_COVERAGE") or IS_VERBOSE


def find_runfiles_root(main_rel_path):
    """Finds the runfiles tree."""
    # When the calling process used the runfiles manifest to resolve the
    # location of this stub script, the path may be expanded. This means
    # argv[0] may no longer point to a location inside the runfiles
    # directory. We should therefore respect RUNFILES_DIR and
    # RUNFILES_MANIFEST_FILE set by the caller.
    runfiles_dir = os.environ.get("RUNFILES_DIR", None)
    if not runfiles_dir:
        runfiles_manifest_file = os.environ.get("RUNFILES_MANIFEST_FILE", "")
        if runfiles_manifest_file.endswith(
            ".runfiles_manifest"
        ) or runfiles_manifest_file.endswith(".runfiles/MANIFEST"):
            runfiles_dir = runfiles_manifest_file[:-9]
    # Be defensive: the runfiles dir should contain our main entry point. If
    # it doesn't, then it must not be our runfiles directory.
    if runfiles_dir and os.path.exists(
        get_windows_path_with_unc_prefix(os.path.join(runfiles_dir, main_rel_path))
    ):
        return runfiles_dir

    # Clear RUNFILES_DIR & RUNFILES_MANIFEST_FILE since the runfiles dir was
    # not found. These can be correctly set for a parent Python process, but
    # inherited by the child, and not correct for it. Later bootstrap code
    # assumes they're are correct if set.
    os.environ.pop("RUNFILES_DIR", None)
    os.environ.pop("RUNFILES_MANIFEST_FILE", None)

    stub_filename = sys.argv[0]
    if not os.path.isabs(stub_filename):
        stub_filename = os.path.join(os.getcwd(), stub_filename)

    while True:
        module_space = stub_filename + (".exe" if IS_WINDOWS else "") + ".runfiles"
        if os.path.isdir(module_space):
            return module_space

        runfiles_pattern = r"(.*\.runfiles)" + (r"\\" if IS_WINDOWS else "/") + ".*"
        matchobj = re.match(runfiles_pattern, stub_filename)
        if matchobj:
            return matchobj.group(1)

        if not os.path.islink(stub_filename):
            break
        target = os.readlink(stub_filename)
        if os.path.isabs(target):
            stub_filename = target
        else:
            stub_filename = os.path.join(os.path.dirname(stub_filename), target)

    # The `--enable_runfiles=false` flag is likely set, which isn't fully
    # supported.
    raise AssertionError("Cannot find .runfiles directory for %s" % sys.argv[0])


def runfiles_envvar(module_space):
    """Finds the runfiles manifest or the runfiles directory.

    Returns:
      A tuple of (var_name, var_value) where var_name is either 'RUNFILES_DIR' or
      'RUNFILES_MANIFEST_FILE' and var_value is the path to that directory or
      file, or (None, None) if runfiles couldn't be found.
    """
    # If this binary is the data-dependency of another one, the other sets
    # RUNFILES_MANIFEST_FILE or RUNFILES_DIR for our sake.
    runfiles = os.environ.get("RUNFILES_MANIFEST_FILE", None)
    if runfiles:
        return ("RUNFILES_MANIFEST_FILE", runfiles)

    runfiles = os.environ.get("RUNFILES_DIR", None)
    if runfiles:
        return ("RUNFILES_DIR", runfiles)

    # Look for the runfiles "output" manifest, argv[0] + ".runfiles_manifest"
    runfiles = module_space + "_manifest"
    if os.path.exists(runfiles):
        return ("RUNFILES_MANIFEST_FILE", runfiles)

    # Look for the runfiles "input" manifest, argv[0] + ".runfiles/MANIFEST"
    # Normally .runfiles_manifest and MANIFEST are both present, but the
    # former will be missing for zip-based builds or if someone copies the
    # runfiles tree elsewhere.
    runfiles = os.path.join(module_space, "MANIFEST")
    if os.path.exists(runfiles):
        return ("RUNFILES_MANIFEST_FILE", runfiles)

    # If running in a sandbox and no environment variables are set, then
    # Look for the runfiles  next to the binary.
    if module_space.endswith(".runfiles") and os.path.isdir(module_space):
        return ("RUNFILES_DIR", module_space)

    return (None, None)


def instrumented_file_paths():
    """Yields tuples of realpath of each instrumented file with the relative path."""
    manifest_filename = os.environ.get("COVERAGE_MANIFEST")
    if not manifest_filename:
        return
    with open(manifest_filename, "r") as manifest:
        for line in manifest:
            filename = line.strip()
            if not filename:
                continue
            try:
                realpath = os.path.realpath(filename)
            except OSError:
                print(
                    "Could not find instrumented file {}".format(filename),
                    file=sys.stderr,
                    flush=True,
                )
                continue
            if realpath != filename:
                print_verbose_coverage("Fixing up {} -> {}".format(realpath, filename))
                yield (realpath, filename)


def unresolve_symlinks(output_filename):
    # type: (str) -> None
    """Replace realpath of instrumented files with the relative path in the lcov output.

    Though we are asking coveragepy to use relative file names, currently
    ignore that for purposes of generating the lcov report (and other reports
    which are not the XML report), so we need to go and fix up the report.

    This function is a workaround for that issue. Once that issue is fixed
    upstream and the updated version is widely in use, this should be removed.

    See https://github.com/nedbat/coveragepy/issues/963.
    """
    substitutions = list(instrumented_file_paths())
    if substitutions:
        unfixed_file = output_filename + ".tmp"
        os.rename(output_filename, unfixed_file)
        with open(unfixed_file, "r") as unfixed:
            with open(output_filename, "w") as output_file:
                for line in unfixed:
                    if line.startswith("SF:"):
                        for realpath, filename in substitutions:
                            line = line.replace(realpath, filename)
                    output_file.write(line)
        os.unlink(unfixed_file)


def _run_py_path(main_filename, *, args, cwd=None):
    # type: (str, str, list[str], dict[str, str]) -> ...
    """Executes the given Python file using the various environment settings."""

    orig_argv = sys.argv
    orig_cwd = os.getcwd()
    try:
        sys.argv = [main_filename] + args
        if cwd:
            os.chdir(cwd)
        print_verbose("run_py: cwd:", os.getcwd())
        print_verbose("run_py: sys.argv: ", values=sys.argv)
        print_verbose("run_py: os.environ:", mapping=os.environ)
        print_verbose("run_py: sys.path:", values=sys.path)
        runpy.run_path(main_filename, run_name="__main__")
    finally:
        os.chdir(orig_cwd)
        sys.argv = orig_argv


def _run_py_module(module_name):
    # Match `python -m` behavior, so modify sys.argv and the run name
    runpy.run_module(module_name, alter_sys=True, run_name="__main__")


def _write_coverage_rc(rcfile_name, *, runfiles_root, source):
    """Write the `.coveragerc` file to use for the coverage collection.

    The user `.coveragerc` files are merged in order: options that are lists
    (e.g. `omit` or `exclude_also`) are combined and the other options are
    overridden. Then the options that are required for Bazel are set.

    Args:
        rcfile_name: the path of the file to write.
        runfiles_root: the absolute path to the runfiles root.
        source: the directories of the instrumented files.
    """
    import configparser

    config = configparser.ConfigParser(interpolation=None)
    if _COVERAGE_RCFILES:
        for short_path in _COVERAGE_RCFILES.split(":"):
            # The `../` prefix is for files in other repos.
            if short_path.startswith("../"):
                rel_path = short_path.removeprefix("../")
            else:
                rel_path = os.path.join(_WORKSPACE_NAME, short_path)
            if IS_WINDOWS:
                rel_path = norm_slashes(rel_path)
            path = os.path.join(runfiles_root, rel_path)
            print_verbose_coverage("merging coveragerc:", path)
            user_config = configparser.ConfigParser(interpolation=None)
            with open(path, encoding="utf-8") as fp:
                user_config.read_file(fp)
            for user_section in user_config.sections():
                # Also accept the `setup.cfg` and `tox.ini` style section names.
                section = user_section.removeprefix("coverage:")
                if not config.has_section(section):
                    config.add_section(section)
                for key, value in user_config.items(user_section, raw=True):
                    if (section, key) in _COVERAGE_LIST_OPTIONS:
                        if config.has_option(section, key):
                            prev = config.get(section, key, raw=True)
                            value = prev + "\n" + value
                    config.set(section, key, value)

    if not config.has_section("run"):
        config.add_section("run")

    def add_to_list(key, values):
        current = config.get("run", key, raw=True, fallback="")
        config.set("run", key, "\n".join([current] + values))

    # The options that are required for Bazel.
    # We need for coveragepy to use relative paths.  This can only be configured
    # using an rc file.
    config.set("run", "relative_files", "True")
    config.set("run", "source", "\n" + "\n".join(sorted(source)))
    config.remove_option("run", "source_dirs")
    config.remove_option("run", "source_pkgs")
    # The path aliases are for `coverage combine`. Here, they rename the
    # measured files, which are then no longer found by their real paths.
    config.remove_section("paths")
    add_to_list(
        "omit",
        [
            # Pipes can't be read back later, which can cause coverage to
            # throw an error when trying to get its source code.
            "/dev/fd/*",
            # The mechanism for finding third-party packages in coverage-py
            # only works for installed packages, not for runfiles. e.g:
            #'$HOME/.local/lib/python3.10/site-packages',
            # '/usr/lib/python',
            # '/usr/lib/python3.10/site-packages',
            # '/usr/local/lib/python3.10/dist-packages'
            # see https://github.com/nedbat/coveragepy/blob/bfb0c708fdd8182b2a9f0fc403596693ef65e475/coverage/inorout.py#L153-L164
            "*/external/*",
        ],
    )
    if COVERAGE_INSTRUMENTED:
        add_to_list("disable_warnings", ["module-not-imported", "no-data-collected"])

    print_verbose_coverage("coveragerc file:", rcfile_name)
    with open(rcfile_name, "w", encoding="utf-8") as rcfile:
        config.write(rcfile)


def _measured_instrumented_files(cov, instrumented_files, relative_dir):
    """Return the instrumented files that `coverage.py` measured.

    `coverage.py` measures all of the files in the directories of the
    instrumented files and, by default, the report analyzes each of them. Bazel
    only keeps the records of the instrumented files, so the analysis of the
    other files is wasted time.

    The files that a `.coveragerc` file omits are not measured, so they are not
    returned.

    Args:
        cov: the `coverage.Coverage` object, after the collection was stopped.
        instrumented_files: the real paths of the instrumented files.
        relative_dir: the working directory when the collection was started.
            `coverage.py` stores the paths of the measured files in it as
            relative paths.

    Returns:
        The list of the real paths, without duplicates.
    """
    measured_files = set()
    for path in cov.get_data().measured_files():
        real_path = os.path.realpath(os.path.join(relative_dir, path))
        measured_files.add(os.path.normcase(real_path))

    # Two manifest entries can be the same file, e.g. a symlink and its target.
    unique_files = dict.fromkeys(instrumented_files)
    return [path for path in unique_files if os.path.normcase(path) in measured_files]


@contextlib.contextmanager
def _maybe_collect_coverage(enable, runfiles_root):
    print_verbose_coverage("enabled:", enable)
    if not enable:
        yield
        return

    instrumented_files = [abs_path for abs_path, _ in instrumented_file_paths()]
    unique_dirs = {os.path.dirname(file) for file in instrumented_files}

    print_verbose_coverage("Instrumented Files:\n" + "\n".join(instrumented_files))
    print_verbose_coverage("Sources:\n" + "\n".join(unique_dirs))

    import coverage
    from coverage.exceptions import NoDataError

    coverage_dir = os.environ["COVERAGE_DIR"]
    unique_id = uuid.uuid4()

    rcfile_name = os.path.join(coverage_dir, ".coveragerc_{}".format(unique_id))
    _write_coverage_rc(rcfile_name, runfiles_root=runfiles_root, source=unique_dirs)
    try:
        cov = coverage.Coverage(
            config_file=rcfile_name,
            branch=True,
            # NOTE: The messages arg controls what coverage prints to stdout/stderr,
            # which can interfere with the Bazel coverage command. Enabling message
            # output is only useful for debugging coverage support.
            messages=is_verbose_coverage(),
        )
        relative_dir = os.getcwd()
        cov.start()
        try:
            yield
        finally:
            cov.stop()
            lcov_path = os.path.join(coverage_dir, "pylcov_{}.dat".format(unique_id))
            print_verbose_coverage("generating lcov from:", lcov_path)
            try:
                cov.lcov_report(
                    # If no instrumented file was measured, the list is empty
                    # and coverage.py reports all of the measured files, as it
                    # did before this argument was set.
                    morfs=_measured_instrumented_files(
                        cov, instrumented_files, relative_dir
                    ),
                    outfile=lcov_path,
                    # Ignore errors because sometimes instrumented files aren't
                    # readable afterwards. e.g. if they come from /dev/fd or if
                    # they were transient code-under-test in /tmp
                    ignore_errors=True,
                )
            except NoDataError:
                # coverage.py raises NoDataError if no instrumented Python code ran
                # (e.g. tests not running Python, or subprocess-only binaries).
                # Skip the report to avoid failing otherwise passing tests.
                # See https://github.com/bazel-contrib/rules_python/issues/2762.
                print_verbose_coverage(
                    "no coverage data collected; skipping lcov report:", lcov_path
                )
            else:
                if os.path.isfile(lcov_path):
                    unresolve_symlinks(lcov_path)
    finally:
        try:
            os.unlink(rcfile_name)
        except OSError as err:
            # It's possible that the profiled program might execute another Python
            # binary through a wrapper that would then delete the rcfile.  Not much
            # we can do about that, besides ignore the failure here.
            print_verbose_coverage("Error removing temporary coverage rc file:", err)


def _add_site_packages(site_packages):
    if sys.prefix != sys.base_prefix:
        venv_root = sys.prefix + os.sep
        saw_venv_site_packages = False
    else:
        venv_root = None
        saw_venv_site_packages = True
    first_global_offset = len(sys.path)
    for i, p in enumerate(sys.path):
        # Handle the Windows venv case: when a temporary directory is created
        # for the venv, we want the build-time venv in runfiles to come after
        # the venv site-packages directory.
        if venv_root:
            is_venv_path = (p + os.sep).startswith(venv_root)
            if is_venv_path:
                if p.endswith("site-packages"):
                    saw_venv_site_packages = True
                is_after_venv_site_packages = False
            else:
                is_after_venv_site_packages = saw_venv_site_packages
        else:
            is_after_venv_site_packages = True

        # We assume the first *-packages is the runtime's.
        # *-packages is matched because Debian may use dist-packages
        # instead of site-packages.
        if p.endswith("-packages") and is_after_venv_site_packages:
            first_global_offset = i
            break
    prev_len = len(sys.path)
    import site

    site.addsitedir(site_packages)
    added_dirs = sys.path[prev_len:]
    del sys.path[prev_len:]
    # Re-insert the binary specific paths so the order is
    # (stdlib, binary specific, runtime site)
    # This matches what a venv's ordering is like.
    sys.path[first_global_offset:0] = added_dirs


def main():
    print_verbose("initial argv:", values=sys.argv)
    print_verbose("initial cwd:", os.getcwd())
    print_verbose("initial environ:", mapping=os.environ)
    print_verbose("initial sys.path:", values=sys.path)

    main_rel_path = None
    # todo: things happen to work because find_runfiles_root
    # ends up using stage2_bootstrap, and ends up computing the proper
    # runfiles root
    if MAIN_PATH:
        main_rel_path = MAIN_PATH
        if IS_WINDOWS:
            main_rel_path = main_rel_path.replace("/", os.sep)

        runfiles_root = find_runfiles_root(main_rel_path)
    else:
        runfiles_root = find_runfiles_root("")

    site_packages = os.path.join(runfiles_root, VENV_ROOT, VENV_SITE_PACKAGES)
    if site_packages not in sys.path and os.path.exists(site_packages):
        # This can happen in a few situations:
        # 1. We're running with a different Python version than was built with.
        #    Things may or may not work. Such a situation is likely due to the
        #    runtime_env toolchain, or some toolchain configuration. In any
        #    case, this better matches how the previous bootstrap=system_python
        #    bootstrap worked (using PYTHONPATH, which isn't version-specific).
        # 2. If site is disabled (`-S` interpreter arg). Some users do this to
        #    prevent interference from the system.
        # 3. If running without a venv configured. This occurs with the
        #    system_python bootstrap.
        print_verbose(
            f"sys.path missing expected site-packages: adding {site_packages}"
        )
        _add_site_packages(site_packages)

    print_verbose("runfiles root:", runfiles_root)

    runfiles_envkey, runfiles_envvalue = runfiles_envvar(runfiles_root)
    if runfiles_envkey:
        os.environ[runfiles_envkey] = runfiles_envvalue

    if MAIN_PATH:
        # Recreate the "add main's dir to sys.path[0]" behavior to match the
        # system-python bootstrap / typical Python behavior.
        #
        # Without safe path enabled, when `python foo/bar.py` is run, python will
        # resolve the foo/bar.py symlink to its real path, then add the directory
        # of that path to sys.path. But, the resolved directory for the symlink
        # depends on if the file is generated or not.
        #
        # When foo/bar.py is a source file, then it's a symlink pointing
        # back to the client source directory. This means anything from that source
        # directory becomes importable, i.e. most code is importable.
        #
        # When foo/bar.py is a generated file, then it's a symlink pointing to
        # somewhere under bazel-out/.../bin, i.e. where generated files are. This
        # means only other generated files are importable (not source files).
        #
        # To replicate this behavior, we add main's directory within the runfiles
        # when safe path or isolated mode isn't enabled.
        if not getattr(sys.flags, "safe_path", False) and not getattr(
            sys.flags, "isolated", False
        ):
            prepend_path_entries = [
                os.path.join(runfiles_root, os.path.dirname(main_rel_path))
            ]
        else:
            prepend_path_entries = []

        main_filename = os.path.join(runfiles_root, main_rel_path)
        main_filename = get_windows_path_with_unc_prefix(main_filename)
        assert os.path.exists(main_filename), (
            "Cannot exec() %r: file not found." % main_filename
        )
        assert os.access(main_filename, os.R_OK), (
            "Cannot exec() %r: file not readable." % main_filename
        )

        sys.stdout.flush()

        sys.path[0:0] = prepend_path_entries
    else:
        main_filename = None

    if os.environ.get("COVERAGE_DIR"):
        import _bazel_site_init

        coverage_enabled = _bazel_site_init.COVERAGE_SETUP
    else:
        coverage_enabled = False

    with _maybe_collect_coverage(enable=coverage_enabled, runfiles_root=runfiles_root):
        if MAIN_PATH:
            # The first arg is this bootstrap, so drop that for the re-invocation.
            _run_py_path(main_filename, args=sys.argv[1:])
        else:
            _run_py_module(MAIN_MODULE)
        sys.exit(0)


# To help eliminate nondeterministic output, particularly when remotely
# executing, we here wrap Python's formatwarning() to cause it to
# produce paths relative to the current directory as of the launch of
# the executable.

original_formatwarning = warnings.formatwarning
original_cwd = os.getcwd()


def relpath_formatwarning(message, category, filename, lineno, line=None):
    # Only paths within the directory are made relative, because the
    # number of `..` in the path to e.g. the stdlib would depend on the
    # depth of the directory.
    try:
        if os.path.isabs(filename) and os.path.normcase(
            os.path.commonpath([filename, original_cwd])
        ) == os.path.normcase(original_cwd):
            filename = os.path.relpath(filename, original_cwd)
    except ValueError:
        # On Windows, paths on different drives don't have a common path.
        pass
    return original_formatwarning(message, category, filename, lineno, line=line)


warnings.formatwarning = relpath_formatwarning

main()
