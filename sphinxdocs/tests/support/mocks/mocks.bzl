"""Mocks for repository_ctx, module_ctx, and repo rules in unit tests."""

load("@bazel_skylib//lib:types.bzl", "types")

def _tag_new(**kwargs):
    """Creates a mock Bzlmod tag.

    Args:
        **kwargs: {type}`dict[str, Any]` tag attributes.

    Returns:
        {type}`struct` mock tag object.
    """
    return struct(**kwargs)

def _module_new(name, *, is_root = False, **tags):
    """Creates a mock Bzlmod module object.

    Args:
        name: {type}`str` name of the module.
        is_root: {type}`bool` whether this is the root module.
        **tags: {type}`dict[str, list[struct]]` lists of mock tag objects.

    Returns:
        {type}`struct` mock module object.
    """
    return struct(
        # bool: Whether this is the root module.
        is_root = is_root,
        # str: Module name.
        name = name,
        # struct: Tag classes mapping tag name to list[struct].
        tags = struct(**tags),
    )

def _mctx_new(*args, modules = None, with_extension_metadata = True):
    """Creates a mock `module_ctx` object.

    Args:
        *args: {type}`tuple[struct, ...]` mock modules passed positionally.
        modules: {type}`list[struct] | None` list of mock modules.
        with_extension_metadata: {type}`bool` whether to include the
            `extension_metadata` method on the returned mock.

    Returns:
        {type}`struct` mock `module_ctx` object with `modules`,
        `extension_metadata_calls`, and optional `extension_metadata`.
    """
    module_list = list(args) + (list(modules) if modules else [])
    for i, mod in enumerate(module_list):
        if mod.is_root and i != 0:
            fail(
                "is_root=True can only be set on the first module in the " +
                "modules list.",
            )

    extension_metadata_calls = []

    def _extension_metadata(**kwargs):
        extension_metadata_calls.append(kwargs)
        return struct(
            # dict[str, Any]: Keyword arguments passed to extension_metadata.
            metadata = kwargs,
        )

    fields = {
        # list[dict[str, Any]]: Recorded extension_metadata keyword args.
        "extension_metadata_calls": extension_metadata_calls,
        # list[struct]: Mock Bzlmod modules visible to the extension.
        "modules": module_list,
    }
    if with_extension_metadata:
        # callable: Records extension metadata calls and returns a stub.
        fields["extension_metadata"] = _extension_metadata

    return struct(**fields)

def _get_download_file_name(url, output = ""):
    if output:
        return str(output)
    return str(url).split("?")[0].split("/")[-1]

def _rctx_new(
        attr = None,
        environ = None,
        mock_files = None,
        mock_downloads = None,
        with_repo_metadata = True):
    """Creates a mock `repository_ctx` object.

    Args:
        attr: {type}`dict[str, Any] | None` repository rule attributes.
        environ: {type}`dict[str, str] | None` environment variables exposed
            via `rctx.getenv()` and `rctx.os.environ`.
        mock_files: {type}`dict[str, str] | None` initial file contents keyed
            by relative path.
        mock_downloads: {type}`dict[str, str] | None` optional canned download
            contents keyed by URL.
        with_repo_metadata: {type}`bool` whether to include the
            `repo_metadata` method on the returned mock.

    Returns:
        {type}`struct` mock `repository_ctx` object with `attr`, `name`, `os`,
        `mock_files`, `download_calls`, `getenv_calls`, `repo_metadata_calls`,
        `file`, `read`, `getenv`, `download`, and optional `repo_metadata`.
    """
    attr = attr or {}
    env = dict(environ or {})
    files = dict(mock_files or {})
    downloads = dict(mock_downloads or {})
    download_calls = []
    getenv_calls = []
    repo_metadata_calls = []

    def _file(path, content = "", executable = True, legacy_utf8 = True):
        _ = executable, legacy_utf8  # @unused
        files[str(path)] = content

    def _getenv(key, default = None):
        getenv_calls.append(key)
        return env.get(key, default)

    def _read(path):
        path_str = str(path)
        if path_str not in files:
            fail("File not found in mock_files: " + path_str)
        return files[path_str]

    def _download(**kwargs):
        download_calls.append(kwargs)
        if downloads:
            # Bazel's repository_ctx.download accepts str or list[str].
            url = kwargs["url"]
            urls = url if types.is_list(url) else [url]
            for u in urls:
                if u in downloads:
                    out = _get_download_file_name(u, kwargs.get("output", ""))
                    files[out] = downloads[u]
                    return struct(
                        # str: Placeholder SHA-256 hex digest.
                        sha256 = "mocksha256",
                        # bool: Whether the mock download succeeded.
                        success = True,
                    )
            if not kwargs.get("allow_fail", False):
                fail("Download not mocked for url: {}".format(urls))
            return struct(
                # bool: Whether the mock download succeeded.
                success = False,
            )
        return struct(
            # str: Placeholder SHA-256 hex digest.
            sha256 = "mocksha256",
            # bool: Whether the mock download succeeded.
            success = True,
        )

    def _repo_metadata(**kwargs):
        repo_metadata_calls.append(kwargs)
        return struct(
            # dict[str, Any]: Keyword arguments passed to repo_metadata.
            metadata = kwargs,
        )

    fields = {
        # struct: Repository rule attributes.
        "attr": struct(**attr),
        # callable: Records download calls and optionally populates mock_files.
        "download": _download,
        # list[dict[str, Any]]: Recorded download keyword arguments.
        "download_calls": download_calls,
        # callable: Writes content to mock_files.
        "file": _file,
        # callable: Looks up an env var in `environ` and records the key.
        "getenv": _getenv,
        # list[str]: Recorded environment variable names passed to `getenv`.
        "getenv_calls": getenv_calls,
        # dict[str, str]: File contents written or pre-populated in the repo.
        "mock_files": files,
        # str: Repository name.
        "name": attr.get("name", "mock"),
        # struct: Mock repository_os with `environ` dict[str, str].
        "os": struct(
            # dict[str, str]: Environment variables visible to the repo rule.
            environ = env,
        ),
        # callable: Reads a file from mock_files.
        "read": _read,
        # list[dict[str, Any]]: Recorded repo_metadata keyword arguments.
        "repo_metadata_calls": repo_metadata_calls,
    }
    if with_repo_metadata:
        # callable: Records repo metadata calls and returns a stub.
        fields["repo_metadata"] = _repo_metadata

    return struct(**fields)

def _repo_new():
    """Creates a mock repository rule recorder.

    Returns:
        {type}`struct` with `calls` (`list[dict[str, Any]]`) and `rule`
        (`callable`).
    """
    calls = []

    def _repo_fn(**kwargs):
        calls.append(kwargs)

    return struct(
        # list[dict[str, Any]]: Keyword arguments from each repo invocation.
        calls = calls,
        # callable: Fake repository rule recording invocations into `calls`.
        rule = _repo_fn,
    )

mocks = struct(
    # callable: Constructor for mock module_ctx objects.
    mctx = _mctx_new,
    # callable: Constructor for mock Bzlmod module objects.
    module = _module_new,
    # callable: Constructor for mock repository_ctx objects.
    rctx = _rctx_new,
    # callable: Constructor for mock repository rule recorders.
    repo = _repo_new,
    # callable: Constructor for mock Bzlmod tag objects.
    tag = _tag_new,
)
