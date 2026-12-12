# Copyright 2018 The Bazel Authors. All rights reserved.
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

"""Alias of `bazel_runfiles.runfiles`, kept for existing imports.

The implementation lives in the `bazel_runfiles` package, whose name can't
clash with other top-level `runfiles` modules (such as the one PyCharm puts
on `sys.path`). Code that uses the `bazel-runfiles` wheel should import from
`bazel_runfiles`, and so can Bazel targets that depend on
`@rules_python//python/bazel_runfiles`. Bazel targets that depend on
`@rules_python//python/runfiles` keep `from python.runfiles import Runfiles`.
"""

# Pick the import by where this module lives rather than by trying one and
# falling back: a fallback would hide a real import error behind an unrelated
# top-level `bazel_runfiles` (for example an older wheel in site-packages).
if __package__ == "runfiles":
    # The `bazel-runfiles` wheel: `runfiles` and `bazel_runfiles` are both
    # top-level packages. Under Bazel this branch never runs.
    from bazel_runfiles.runfiles import *  # noqa: F403
    from bazel_runfiles.runfiles import (  # noqa: F401
        _DirectoryBased,
        _ManifestBased,
        _RepositoryMapping,
        _Runfiles,
    )
else:
    # The Bazel target: `python.runfiles` or `rules_python.python.runfiles`.
    # The sibling path keeps it on the copy from this repo, even when another
    # `bazel_runfiles` (for example from PyPI) is importable.
    from ..bazel_runfiles.bazel_runfiles.runfiles import *  # noqa: F403
    from ..bazel_runfiles.bazel_runfiles.runfiles import (  # noqa: F401
        _DirectoryBased,
        _ManifestBased,
        _RepositoryMapping,
        _Runfiles,
    )
