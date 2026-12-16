# Copyright 2023 The Bazel Authors. All rights reserved.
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
"""PYTHON RULE IMPLEMENTATION ONLY: Do not use outside of the rule implementations and their tests.

Adapter for accessing `cc_helper`.

It is the one of rules_cc where rules_cc has it (bzlmod) and Bazel's built-in
one otherwise (WORKSPACE, which stays on an older rules_cc), because the C++
rules are moving out of Bazel.

These may change at any time and are closely coupled to the rule implementation.
"""

load("@rules_python_internal//:cc_helper.bzl", _rules_cc_cc_helper = "cc_helper")
load(":py_internal.bzl", "py_internal")

cc_helper = _rules_cc_cc_helper or getattr(py_internal, "cc_helper", None)
