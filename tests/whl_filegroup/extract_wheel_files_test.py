import tempfile
import unittest
from pathlib import Path

from python.private.whl_filegroup import extract_wheel_files

_WHEEL = Path("examples/wheel/example_minimal_package-0.0.1-py3-none-any.whl")


class WheelRecordTest(unittest.TestCase):
    def test_get_wheel_record(self) -> None:
        record = extract_wheel_files.get_record(_WHEEL)
        expected = (
            "examples/wheel/lib/data,with,commas.txt",
            "examples/wheel/lib/data.txt",
            "examples/wheel/lib/module_with_data.py",
            "examples/wheel/lib/module_with_type_annotations.py",
            "examples/wheel/lib/module_with_type_annotations.pyi",
            "examples/wheel/lib/simple_module.py",
            "examples/wheel/main.py",
            "example_minimal_package-0.0.1.dist-info/WHEEL",
            "example_minimal_package-0.0.1.dist-info/METADATA",
            "example_minimal_package-0.0.1.dist-info/RECORD",
        )
        self.maxDiff = None
        self.assertEqual(list(record), list(expected))

    def test_get_files(self) -> None:
        pattern = r"(examples/wheel/lib/.*\.txt$|.*main)"
        record = extract_wheel_files.get_record(_WHEEL)
        files = extract_wheel_files.get_files(record, pattern)
        expected = [
            "examples/wheel/lib/data,with,commas.txt",
            "examples/wheel/lib/data.txt",
            "examples/wheel/main.py",
        ]
        self.assertEqual(files, expected)

    def test_extract(self) -> None:
        files = {
            "examples/wheel/lib/data,with,commas.txt",
            "examples/wheel/lib/data.txt",
            "examples/wheel/main.py",
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            outdir = Path(tmpdir)
            extract_wheel_files.extract_files(_WHEEL, files, outdir)
            extracted_files = {
                f.relative_to(outdir).as_posix()
                for f in outdir.glob("**/*")
                if f.is_file()
            }
        self.assertEqual(extracted_files, files)

    def test_subcommand_validation(self) -> None:
        with self.assertRaises(SystemExit) as cm:
            extract_wheel_files.main([])
        self.assertEqual(cm.exception.code, 1)

        with self.assertRaises(SystemExit) as cm:
            extract_wheel_files.main(["wrong_subcommand"])
        self.assertEqual(cm.exception.code, 1)

        for help_arg in ("-h", "--help", "help"):
            with self.assertRaises(SystemExit) as cm:
                extract_wheel_files.main([help_arg])
            self.assertEqual(cm.exception.code, 0)

        for help_arg in ("-h", "--help"):
            with self.assertRaises(SystemExit) as cm:
                extract_wheel_files.main(["extract_wheel_files", help_arg])
            self.assertEqual(cm.exception.code, 0)

        with tempfile.TemporaryDirectory() as tmpdir:
            outdir = Path(tmpdir)
            extract_wheel_files.main(
                ["extract_wheel_files", str(_WHEEL), str(outdir), r".*main\.py$"]
            )
            extracted_files = {
                f.relative_to(outdir).as_posix()
                for f in outdir.glob("**/*")
                if f.is_file()
            }
        self.assertEqual(extracted_files, {"examples/wheel/main.py"})


if __name__ == "__main__":
    unittest.main()
