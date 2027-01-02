# Copyright 2024 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Functionality shared only by repository rule phase code.

This code should only be loaded and used during the repository phase.
"""

load(":envvars.bzl", "envvars")

# The most characters of path arguments for one `mkdir` call. Windows has the
# smallest limit for a command line, 32767 characters including the program
# and the quotes, so stay well below it. Other platforms allow much more.
_MKDIR_MAX_ARGS_LEN = 24000

def _is_repo_debug_enabled(mrctx):
    """Tells if debbugging output is requested during repo operatiosn.

    Args:
        mrctx: repository_ctx or module_ctx object

    Returns:
        True if enabled, False if not.
    """
    return mrctx.getenv(envvars.REPO_DEBUG) == "1"

def _logger(mrctx = None, name = None, verbosity_level = None, printer = None, mod = None):
    """Creates a logger instance for printing messages.

    Args:
        mrctx: repository_ctx or module_ctx object. If the attribute
            `_rule_name` is present, it will be included in log messages.
        name: name for the logger. Optional for repository_ctx usage.
        verbosity_level: {type}`int | None` verbosity level. If not set,
            taken from `mrctx`.
        printer: a function to use for printing. Defaults to `print` or `fail` depending
            on the logging method.
        mod: {type}`module_ctx.module`. The module for which the logger is created.

    Returns:
        A struct with attributes logging: trace, debug, info, warn, fail.
        Please use `return logger.fail` when using the `fail` method, because
        it makes `buildifier` happy and ensures that other implementation of
        the logger injected into the function work as expected by terminating
        on the given line.
    """
    default_verbosity_level = "WARN"
    if mod:
        if name:
            name = "{}:{}".format(mod.name, name)
        else:
            name = mod.name

        if not mod.is_root:
            default_verbosity_level = "ERROR"  # the warnings are non actionable anyway, but we should keep them.

    if verbosity_level == None:
        if _is_repo_debug_enabled(mrctx):
            default_verbosity_level = "DEBUG"

        env_var_verbosity = mrctx.getenv(envvars.REPO_DEBUG_VERBOSITY)
        verbosity_level = env_var_verbosity or default_verbosity_level

    verbosity = {
        "DEBUG": 2,
        "ERROR": -1,
        "FAIL": -1,
        "INFO": 1,
        "TRACE": 3,
        "WARN": 0,
    }.get(verbosity_level, 0)

    if hasattr(mrctx, "attr"):
        rctx = mrctx  # This is `repository_ctx`.
        name = name or "{}(@@{})".format(getattr(rctx.attr, "_rule_name", "?"), rctx.name)
    elif not name:
        fail("The name has to be specified when using the logger with `module_ctx`")

    failures = []

    def _log(enabled_on_verbosity, level, message_cb_or_str, printer = print):
        if verbosity < enabled_on_verbosity:
            return

        if level == "FAIL":
            failures.append(None)

        if type(message_cb_or_str) == "string":
            message = message_cb_or_str
        else:
            message = message_cb_or_str()

        # NOTE: printer may be the `fail` function.
        printer("\nrules_python:{} {}:".format(
            name,
            level.upper(),
        ), message)  # buildifier: disable=print

    return struct(
        trace = lambda message_cb: _log(3, "TRACE", message_cb, printer or print),
        debug = lambda message_cb: _log(2, "DEBUG", message_cb, printer or print),
        info = lambda message_cb: _log(1, "INFO", message_cb, printer or print),
        warn = lambda message_cb: _log(0, "WARNING", message_cb, printer or print),
        fail = lambda message_cb: _log(-1, "FAIL", message_cb, printer or fail),
        failed = lambda: len(failures) != 0,
    )

def _execute_internal(
        mrctx,
        *,
        op,
        fail_on_error = False,
        arguments,
        environment = {},
        logger = None,
        log_stdout = True,
        log_stderr = True,
        **kwargs):
    """Execute a subprocess with debugging instrumentation.

    Args:
        mrctx: module_ctx or repository_ctx object
        op: string, brief description of the operation this command
            represents. Used to succintly describe it in logging and
            error messages.
        fail_on_error: bool, True if fail() should be called if the command
            fails (non-zero exit code), False if not.
        arguments: list of arguments; see module_ctx.execute#arguments or
            repository_ctx#arguments.
        environment: optional dict of the environment to run the command
            in; see module_ctx.execute#environment or
            repository_ctx.execute#environment.
        logger: optional `Logger` to use for logging execution details. Must be
            specified when using module_ctx. If not specified, a default will
            be created.
        log_stdout: If True (the default), write stdout to the logged message. Setting
            to False can be useful for large stdout messages or for secrets.
        log_stderr: If True (the default), write stderr to the logged message. Setting
            to False can be useful for large stderr messages or for secrets.
        **kwargs: additional kwargs to pass onto rctx.execute

    Returns:
        exec_result object, see repository_ctx.execute return type.
    """
    if not logger and hasattr(mrctx, "attr"):
        rctx = mrctx
        logger = _logger(rctx)
    elif not logger:
        fail("logger must be specified when using 'module_ctx'")

    logger.debug(lambda: (
        "repo.execute: {op}: start\n" +
        "  command: {cmd}\n" +
        "  working dir: {cwd}\n" +
        "  timeout: {timeout}\n" +
        "  environment:{env_str}\n"
    ).format(
        op = op,
        cmd = _args_to_str(arguments),
        cwd = _cwd_to_str(mrctx, kwargs),
        timeout = _timeout_to_str(kwargs),
        env_str = _env_to_str(environment),
    ))

    mrctx.report_progress("Running {}".format(op))
    result = mrctx.execute(arguments, environment = environment, **kwargs)

    if fail_on_error and result.return_code != 0:
        return logger.fail((
            "repo.execute: {op}: end: failure:\n" +
            "  command: {cmd}\n" +
            "  return code: {return_code}\n" +
            "  working dir: {cwd}\n" +
            "  timeout: {timeout}\n" +
            "  environment:{env_str}\n" +
            "{output}"
        ).format(
            op = op,
            cmd = _args_to_str(arguments),
            return_code = result.return_code,
            cwd = _cwd_to_str(mrctx, kwargs),
            timeout = _timeout_to_str(kwargs),
            env_str = _env_to_str(environment),
            output = _outputs_to_str(result, log_stdout = log_stdout, log_stderr = log_stderr),
        ))
    elif _is_repo_debug_enabled(mrctx):
        logger.debug((
            "repo.execute: {op}: end: {status}\n" +
            "  return code: {return_code}\n" +
            "{output}"
        ).format(
            op = op,
            status = "success" if result.return_code == 0 else "failure",
            return_code = result.return_code,
            output = _outputs_to_str(result, log_stdout = log_stdout, log_stderr = log_stderr),
        ))

    result_kwargs = {k: getattr(result, k) for k in dir(result) if k not in ["to_json", "to_proto"]}
    return struct(
        describe_failure = lambda: _execute_describe_failure(
            op = op,
            arguments = arguments,
            result = result,
            mrctx = mrctx,
            kwargs = kwargs,
            environment = environment,
            log_stdout = log_stdout,
            log_stderr = log_stderr,
        ),
        **result_kwargs
    )

def _execute_unchecked(*args, **kwargs):
    """Execute a subprocess.

    Additional information will be printed if debug output is enabled.

    Args:
        *args: see _execute_internal
        **kwargs: see _execute_internal

    Returns:
        exec_result object, see repository_ctx.execute return type.
    """
    return _execute_internal(fail_on_error = False, *args, **kwargs)

def _execute_checked(*args, **kwargs):
    """Execute a subprocess, failing for a non-zero exit code.

    If the command fails, then fail() is called with detailed information
    about the command and its failure.

    Args:
        *args: see _execute_internal
        **kwargs: see _execute_internal

    Returns:
        exec_result object, see repository_ctx.execute return type.
    """
    return _execute_internal(fail_on_error = True, *args, **kwargs)

def _execute_checked_stdout(*args, **kwargs):
    """Calls execute_checked, but only returns the stdout value."""
    return _execute_checked(*args, **kwargs).stdout

def _execute_describe_failure(
        *,
        op,
        arguments,
        result,
        mrctx,
        kwargs,
        environment,
        log_stdout = True,
        log_stderr = True):
    return (
        "repo.execute: {op}: failure:\n" +
        "  command: {cmd}\n" +
        "  return code: {return_code}\n" +
        "  working dir: {cwd}\n" +
        "  timeout: {timeout}\n" +
        "  environment:{env_str}\n" +
        "{output}"
    ).format(
        op = op,
        cmd = _args_to_str(arguments),
        return_code = result.return_code,
        cwd = _cwd_to_str(mrctx, kwargs),
        timeout = _timeout_to_str(kwargs),
        env_str = _env_to_str(environment),
        output = _outputs_to_str(result, log_stdout = log_stdout, log_stderr = log_stderr),
    )

def _which_checked(mrctx, binary_name):
    """Tests to see if a binary exists, and otherwise fails with a message.

    Args:
        binary_name: name of the binary to find.
        mrctx: module_ctx or repository_ctx.

    Returns:
        mrctx.Path for the binary.
    """
    result = _which_unchecked(mrctx, binary_name)
    if result.binary == None:
        fail(result.describe_failure())
    return result.binary

def _which_unchecked(mrctx, binary_name):
    """Tests to see if a binary exists.

    Watches the `PATH` environment variable if the binary doesn't exist.

    Args:
        binary_name: name of the binary to find.
        mrctx: repository context.

    Returns:
        `struct` with attributes:
        * `binary`: `repository_ctx.Path`
        * `describe_failure`: `Callable | None`; takes no args. If the
          binary couldn't be found, provides a detailed error description.
    """
    binary = mrctx.which(binary_name)
    if binary:
        mrctx.watch(binary)
        describe_failure = None
    else:
        path = mrctx.getenv("PATH", "")
        describe_failure = lambda: _which_describe_failure(binary_name, path)

    return struct(
        binary = binary,
        describe_failure = describe_failure,
    )

def _which_describe_failure(binary_name, path):
    if "\\" in path or ";" in path:
        path_parts = path.split(";")
    else:
        path_parts = path.split(":")
    for i, v in enumerate(path_parts):
        path_parts[i] = "  [{}]: {}".format(i, v)
    return (
        "Unable to find the binary '{binary_name}' on PATH.\n" +
        "  PATH entries:\n" +
        "{path_str}"
    ).format(
        binary_name = binary_name,
        path_str = "\n".join(path_parts),
    )

def _batch_by_length(args):
    """Splits `args` into consecutive batches that fit a command line.

    Each argument counts with its quotes and a separator. An argument that is
    longer than `_MKDIR_MAX_ARGS_LEN` gets a batch of its own.

    Args:
        args: {type}`list[str]` The arguments, in order.

    Returns:
        {type}`list[list[str]]` The batches.
    """
    batches = []
    batch = []
    batch_len = 0
    for arg in args:
        arg_len = len(arg) + 3
        if batch and batch_len + arg_len > _MKDIR_MAX_ARGS_LEN:
            batches.append(batch)
            batch = []
            batch_len = 0
        batch.append(arg)
        batch_len += arg_len
    if batch:
        batches.append(batch)
    return batches

def _mkdir(mrctx, path):
    path = mrctx.path(path)
    if path.exists:
        return path

    repo_root = str(mrctx.path("."))
    path_str = str(path)

    if not _is_relative_to(mrctx, path_str, repo_root):
        mkdir_bin = mrctx.which("mkdir")
        if not mkdir_bin:
            return None
        res = mrctx.execute([mkdir_bin, "-p", path_str])
        if res.return_code != 0:
            return None
        return path
    else:
        placeholder = path.get_child(".placeholder")
        mrctx.file(placeholder)
        mrctx.delete(placeholder)
        return path

def _mkdirs(mrctx, paths):
    """Like `mkdir` for many paths, but spawns far fewer processes.

    Directories outside the repository root are created with batched
    `mkdir -p` invocations, so that e.g. a hundred directories do not take a
    hundred process spawns. A batch holds as many paths as fit in a command
    line. Failures are ignored, like with `mkdir`.

    Args:
        mrctx: module_ctx or repository_ctx.
        paths: {type}`list[str]` The absolute directories to create.
    """
    repo_root = str(mrctx.path("."))
    outside = []
    for p in paths:
        if mrctx.path(p).exists:
            continue
        if _is_relative_to(mrctx, p, repo_root):
            _mkdir(mrctx, p)
        else:
            outside.append(p)

    if not outside:
        return
    mkdir_bin = mrctx.which("mkdir")
    if not mkdir_bin:
        return
    for batch in _batch_by_length(outside):
        # A failed batch must not stop the later ones: failures are ignored,
        # and each batch holds unrelated directories.
        mrctx.execute([mkdir_bin, "-p", "--"] + batch)

def _norm_path(mrctx, p):
    p = str(p)

    # Windows is case-insensitive
    if _get_platforms_os_name(mrctx) == "windows":
        return p.lower()
    return p

def _relative_to(mrctx, path, parent, fail = fail):
    path_str = str(path)
    parent_str = str(parent)
    path_d = _norm_path(mrctx, path_str) + "/"
    parent_d = _norm_path(mrctx, parent_str) + "/"
    if path_d.startswith(parent_d):
        return path_str[len(parent_str):].removeprefix("/")
    else:
        fail("{} is not relative to {}".format(path, parent))

def _is_relative_to(mrctx, path, parent):
    """Tell if `path` is equal to or beneath `parent`."""
    path_d = _norm_path(mrctx, path) + "/"
    parent_d = _norm_path(mrctx, parent) + "/"
    return path_d.startswith(parent_d)

def _repo_root_relative_path(mrctx, path):
    """Takes a path object and returns a repo-relative path string.

    Args:
        mrctx: module_ctx or repository_ctx
        path: {type}`path` a path within `mrctx`

    Returns:
        {type}`str` a repo-root-relative path string.
    """
    repo_root = str(mrctx.path("."))
    path_str = str(path)
    return _relative_to(mrctx, path_str, repo_root)

def _args_to_str(arguments):
    return " ".join([_arg_repr(a) for a in arguments])

def _arg_repr(value):
    if _arg_should_be_quoted(value):
        return repr(value)
    else:
        return str(value)

_SPECIAL_SHELL_CHARS = [" ", "'", '"', "{", "$", "("]

def _arg_should_be_quoted(value):
    # `value` may be non-str, such as mrctx.path objects
    value_str = str(value)
    for char in _SPECIAL_SHELL_CHARS:
        if char in value_str:
            return True
    return False

def _cwd_to_str(mrctx, kwargs):
    cwd = kwargs.get("working_directory")
    if not cwd:
        cwd = "<default: {}>".format(mrctx.path(""))
    return cwd

def _env_to_str(environment):
    if not environment:
        env_str = " <default environment>"
    else:
        env_str = "\n".join(["{}={}".format(k, repr(v)) for k, v in environment.items()])
        env_str = "\n" + env_str
    return env_str

def _timeout_to_str(kwargs):
    return kwargs.get("timeout", "<default timeout>")

def _outputs_to_str(result, log_stdout = True, log_stderr = True):
    lines = []
    items = [
        ("stdout", result.stdout if log_stdout else "<log_stdout = False; skipping>"),
        ("stderr", result.stderr if log_stderr else "<log_stderr = False; skipping>"),
    ]
    for name, content in items:
        if content:
            lines.append("===== {} start =====".format(name))

            # Prevent adding an extra new line, which makes the output look odd.
            if content.endswith("\n"):
                lines.append(content[:-1])
            else:
                lines.append(content)
            lines.append("===== {} end =====".format(name))
        else:
            lines.append("<{} empty>".format(name))
    return "\n".join(lines)

# This includes the vendored _translate_cpu and _translate_os from
# @platforms//host:extension.bzl at version 0.0.9 so that we don't
# force the users to depend on it.

def _get_platforms_os_name(mrctx):
    """Return the name in @platforms//os for the host os.

    Args:
        mrctx: {type}`module_ctx | repository_ctx`

    Returns:
        `str`. The target name.
    """
    os = mrctx.os.name.lower()

    if os.startswith("mac os"):
        return "osx"
    if os.startswith("freebsd"):
        return "freebsd"
    if os.startswith("openbsd"):
        return "openbsd"
    if os.startswith("linux"):
        return "linux"
    if os.startswith("windows"):
        return "windows"
    return os

def _get_platforms_cpu_name(mrctx):
    """Return the name in @platforms//cpu for the host arch.

    Args:
        mrctx: module_ctx or repository_ctx.

    Returns:
        `str`. The target name.
    """
    arch = mrctx.os.arch.lower()

    if arch in ["i386", "i486", "i586", "i686", "i786", "x86"]:
        return "x86_32"
    if arch in ["amd64", "x86_64", "x64"]:
        return "x86_64"
    if arch in ["ppc", "ppc64"]:
        return "ppc"
    if arch in ["ppc64le"]:
        return "ppc64le"
    if arch in ["arm", "armv7l"]:
        return "arm"
    if arch in ["aarch64"]:
        return "aarch64"
    if arch in ["s390x", "s390"]:
        return "s390x"
    if arch in ["mips64el", "mips64"]:
        return "mips64"
    if arch in ["riscv64"]:
        return "riscv64"
    return arch

def _extract(mrctx, *, archive, supports_whl_extraction = False, extract_needs_chmod = False, **kwargs):
    """Extract an archive

    TODO: remove when the earliest supported bazel version is at least 8.3.

    Note, we are using the parameter here because there is very little ways how we can detect
    whether we can support just extracting the whl.
    """
    archive_original = None
    if not supports_whl_extraction and archive.basename.endswith(".whl"):
        archive_original = archive
        archive = mrctx.path(archive.basename + ".zip")
        mrctx.symlink(archive_original, archive)

    mrctx.extract(
        archive = archive,
        **kwargs
    )
    if archive_original:
        if not mrctx.delete(archive):
            fail("Failed to remove the symlink after extracting")

    if extract_needs_chmod:
        _maybe_fix_permissions(mrctx, whl_path = archive)

def _maybe_fix_permissions(mrctx, *, whl_path, logger = None):
    if not logger and hasattr(mrctx, "attr"):
        logger = _logger(mrctx)
    elif not logger:
        fail("logger must be specified when using 'module_ctx'")

    os_name = _get_platforms_os_name(mrctx)
    if os_name != "windows":
        result = _execute_unchecked(
            mrctx,
            op = "Fixing wheel permissions {}".format(whl_path),
            arguments = ["chmod", "-R", "a+rX", "."],
            logger = logger,
        )
        if result.return_code != 0:
            logger.warn(lambda: "Failed to fix file permissions: {}".format(result.stderr))

def _rename(mrctx, src, dest):
    """Rename a file or directory.

    TODO: remove when the earliest supported bazel version is at least 8.0.

    Args:
        mrctx: module_ctx or repository_ctx object
        src: {type}`path` the source path
        dest: {type}`path` the destination path
    """
    if hasattr(mrctx, "rename"):
        mrctx.rename(src, dest)
        return

    # Fallback for Bazel < 8.0
    os_name = _get_platforms_os_name(mrctx)
    if os_name == "windows":
        # On Windows, we use `cmd.exe /c move` to rename files/directories.
        # We need to use backslashes for the paths.
        res = mrctx.execute([
            "cmd.exe",
            "/c",
            "move",
            str(src).replace("/", "\\"),
            str(dest).replace("/", "\\"),
        ])
    else:
        res = mrctx.execute(["mv", str(src), str(dest)])

    if res.return_code != 0:
        fail("Failed to rename {} to {}: {}".format(src, dest, res.stderr))

def _platform_key(os_name, arch):
    """Returns the `{os}_{arch}` name of a platform, e.g. `linux_x86_64`.

    Args:
        os_name: {type}`str` the OS name.
        arch: {type}`str` the CPU name.

    Returns:
        {type}`str` the platform key.
    """
    return "{}_{}".format(os_name, arch)

repo_utils = struct(
    # keep-sorted start
    execute_checked = _execute_checked,
    execute_checked_stdout = _execute_checked_stdout,
    execute_unchecked = _execute_unchecked,
    extract = _extract,
    get_platforms_cpu_name = _get_platforms_cpu_name,
    get_platforms_os_name = _get_platforms_os_name,
    is_relative_to = _is_relative_to,
    is_repo_debug_enabled = _is_repo_debug_enabled,
    logger = _logger,
    maybe_fix_permissions = _maybe_fix_permissions,
    mkdir = _mkdir,
    mkdirs = _mkdirs,
    norm_path = _norm_path,
    platform_key = _platform_key,
    relative_to = _relative_to,
    rename = _rename,
    repo_root_relative_path = _repo_root_relative_path,
    which_checked = _which_checked,
    which_unchecked = _which_unchecked,
    # keep-sorted end
)
