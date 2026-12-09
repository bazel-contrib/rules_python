"""Runs the py_binary that is a data dependency of this binary."""

import os
import subprocess

data_bin = os.path.join(os.path.dirname(__file__), "zip_data_bin")
subprocess.run([data_bin], check=True)
