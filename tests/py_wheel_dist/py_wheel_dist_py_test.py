"""Unit tests for py_wheel_dist CLI subcommand validation."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from python.private import py_wheel_dist


class PyWheelDistTest(unittest.TestCase):
    def test_subcommand_validation_and_copy(self) -> None:
        with self.assertRaises(SystemExit) as cm:
            py_wheel_dist.main([])
        self.assertEqual(cm.exception.code, 1)

        with self.assertRaises(SystemExit) as cm:
            py_wheel_dist.main(["wrong_subcommand"])
        self.assertEqual(cm.exception.code, 1)

        for help_arg in ("-h", "--help", "help"):
            with self.assertRaises(SystemExit) as cm:
                py_wheel_dist.main([help_arg])
            self.assertEqual(cm.exception.code, 0)

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            wheel = tmp_dir / "input.whl"
            wheel.write_bytes(b"wheel-bytes")
            name_file = tmp_dir / "name.txt"
            name_file.write_text("pkg-1.0.0-py3-none-any.whl\n", encoding="utf-8")
            out_dir = tmp_dir / "dist"

            py_wheel_dist.main(
                [
                    "py_wheel_dist",
                    f"--wheel={wheel}",
                    f"--name_file={name_file}",
                    f"--output={out_dir}",
                ]
            )

            copied = out_dir / "pkg-1.0.0-py3-none-any.whl"
            self.assertEqual(copied.read_bytes(), b"wheel-bytes")


if __name__ == "__main__":
    unittest.main()
