# Copyright 2026 The Bazel Authors. All rights reserved.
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

"""Labels for the rules_cc `cc/common` bzl_library targets."""

load(":bzlmod_enabled.bzl", "BZLMOD_ENABLED")

def cc_common_deps(*names):
    """Returns the rules_cc `cc/common` targets to depend on.

    Bzlmod uses rules_cc 0.2.28 or newer, where `@rules_cc//cc/common` is
    deprecated in favor of the individual targets. WORKSPACE builds pin an older
    rules_cc that only has the aggregate target.

    Args:
        *names: target names under `@rules_cc//cc/common`, e.g. `cc_info`.

    Returns:
        A list of labels.
    """
    if BZLMOD_ENABLED:
        return ["@rules_cc//cc/common:" + n for n in names]
    return ["@rules_cc//cc/common"]
