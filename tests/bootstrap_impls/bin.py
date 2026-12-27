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

import os
import signal
import sys

# LINT.IfChange(wait_for_signal)
if sys.argv[1:] in (["handled"], ["unhandled"]):
    handle_signal = sys.argv[1:] == ["handled"]
    if handle_signal:
        signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})

    print(f"file: {__file__}", flush=True)
    print(f"ready:{os.getpid()}", flush=True)
    if handle_signal:
        # Receive SIGTERM synchronously so it cannot interrupt print()
        # re-entrantly or arrive before signal.pause() blocks.
        signum = signal.sigwait({signal.SIGTERM})
        print(f"received:{signum}", flush=True)
    else:
        signal.pause()
    raise SystemExit(0)
# LINT.ThenChange(//tests/py_zipapp/main.py:wait_for_signal)

print("Hello")
print(
    "RULES_PYTHON_ZIP_DIR:{}".format(sys._xoptions.get("RULES_PYTHON_ZIP_DIR", "UNSET"))
)
print("PYTHONSAFEPATH:", os.environ.get("PYTHONSAFEPATH", "UNSET") or "EMPTY")
print("sys.flags.safe_path:", sys.flags.safe_path)
print("file:", __file__)
print("sys.executable:", sys.executable)
print("sys.executable is symlink:", os.path.islink(sys.executable))
print("sys.prefix:", sys.prefix)
print("sys._base_executable:", getattr(sys, "_base_executable", None))
