(toolchains) The `python` extension's result no longer depends on the host:
each `<name>_host` repo lists every platform's runtime and picks the host's
when it is fetched. A version with no runtime for the host now fails only when
its `_host` repo is fetched on that host, instead of the repo being skipped.
