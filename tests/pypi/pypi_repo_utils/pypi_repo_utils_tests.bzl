# Copyright 2026 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:pypi_repo_utils.bzl", "pypi_repo_utils")  # buildifier: disable=bzl-visibility

_tests = []

_MESSAGE = "There is no Python 3.12.99 runtime for the host"

def _mock_path(path, files):
    return struct(
        exists = path in files,
        get_child = lambda name: _mock_path(path + "/" + name, files),
        realpath = path,
        _path = path,
    )

def _mock_mrctx(files):
    return struct(
        os = struct(name = "windows", arch = "aarch64"),
        path = lambda label: struct(dirname = _mock_path("/repo", files)),
        read = lambda p: files[p._path],
    )

def _resolve(files):
    errors = []
    got = pypi_repo_utils.resolve_python_interpreter(
        _mock_mrctx(files),
        python_interpreter_target = Label("@python_3_12_99_host//:python"),
        _fail = errors.append,
    )
    return got, errors

def _test_host_repo_without_runtime(env):
    got, errors = _resolve({"/repo/NO_HOST_RUNTIME.txt": _MESSAGE})
    env.expect.that_collection(errors).contains_exactly([_MESSAGE])
    env.expect.that_bool(got == None).equals(True)

_tests.append(_test_host_repo_without_runtime)

def _test_host_repo_with_runtime(env):
    got, errors = _resolve({})
    env.expect.that_collection(errors).contains_exactly([])
    env.expect.that_str(got).equals("/repo/python")

_tests.append(_test_host_repo_with_runtime)

def pypi_repo_utils_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
