# Copyright 2023 The Bazel Authors. All rights reserved.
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

"""
console_script generator from entry_points.txt contents.

Usage:
    py_console_script_gen.py py_console_script_gen [options] <entry_points.txt> <out>

Input file format:
    An INI-style `entry_points.txt` file containing a `[console_scripts]`
    section, and an optional template file with `%shebang%`, `%module%`,
    `%attr%`, and `%entry_point%` placeholders.

For Python versions earlier than 3.11 and for earlier bazel versions than 7.0 we need to workaround the issue of
sys.path[0] breaking out of the runfiles tree see the following for more context:
* https://github.com/bazel-contrib/rules_python/issues/382
* https://github.com/bazelbuild/bazel/pull/15701

In affected bazel and Python versions we see in programs such as `flake8`, `pylint` or `pytest` errors because the
first `sys.path` element is outside the `runfiles` directory and if the `name` of the `py_binary` is the same as
the program name, then the script (e.g. `flake8`) will start failing whilst trying to import its own internals from
the bazel entrypoint script.

The mitigation strategy is to remove the first entry in the `sys.path` if it does not have `.runfiles` and it seems
to fix the behaviour of console_scripts under `bazel run`.

This would not happen if we created a console_script binary in the root of an external repository, e.g.
`@pypi_pylint//` because the path for the external repository is already in the runfiles directory.
"""

from __future__ import annotations

import argparse
import configparser
import pathlib
import sys
from collections.abc import Sequence

_ENTRY_POINTS_TXT = "entry_points.txt"
_SUBCOMMAND = "py_console_script_gen"

_TEMPLATE = """\
{shebang}import sys

# See @rules_python//python/private:py_console_script_gen.py for explanation
if getattr(sys.flags, "safe_path", False):
    # We are running on Python 3.11 and we don't need this workaround
    pass
elif ".runfiles" not in sys.path[0]:
    sys.path = sys.path[1:]

try:
    from {module} import {attr}
except ImportError:
    entries = "\\n".join(sys.path)
    print("Printing sys.path entries for easier debugging:", file=sys.stderr)
    print(f"sys.path is:\\n{{entries}}", file=sys.stderr)
    raise

if __name__ == "__main__":
    sys.exit({entry_point}())  # pyrefly: ignore[not-callable]
"""


class EntryPointsParser(configparser.ConfigParser):
    """A class handling entry_points.txt

    See https://packaging.python.org/en/latest/specifications/entry-points/
    """

    def optionxform(self, optionstr: str) -> str:
        return str(optionstr)


def _guess_entry_point(guess: str, console_scripts: dict[str, str]) -> str | None:
    for key, candidate in console_scripts.items():
        if guess == key:
            return candidate


def run(
    *,
    entry_points: pathlib.Path,
    out: pathlib.Path,
    console_script: str | None,
    console_script_guess: str,
    shebang: str,
    template: pathlib.Path | None = None,
):
    """Run the generator

    Args:
        entry_points: The entry_points.txt file to be parsed.
        out: The output file.
        console_script: The console_script entry in the entry_points.txt file.
        console_script_guess: The string used for guessing the console_script if it is not provided.
        shebang: The shebang to use for the entry point python file. Defaults to empty string (no shebang).
        template: Optional path to the template file using `%shebang%`, `%module%`, `%attr%`, and
            `%entry_point%` placeholders.
    """
    config = EntryPointsParser()
    config.read(entry_points)

    try:
        console_scripts = dict(config["console_scripts"])
    except KeyError:
        raise RuntimeError(
            f"The package does not provide any console_scripts in its {_ENTRY_POINTS_TXT}"
        )

    if console_script:
        try:
            entry_point = console_scripts[console_script]
        except KeyError:
            available = ", ".join(sorted(console_scripts.keys()))
            raise RuntimeError(
                f"The console_script '{console_script}' was not found, only the following are available: {available}"
            ) from None
    else:
        # Get rid of the extension and the common prefix
        entry_point = _guess_entry_point(
            guess=console_script_guess,
            console_scripts=console_scripts,
        )

        if not entry_point:
            available = ", ".join(sorted(console_scripts.keys()))
            raise RuntimeError(
                f"Tried to guess that you wanted '{console_script_guess}', but could not find it. "
                f"Please select one of the following console scripts: {available}"
            ) from None

    module, _, entry_point = entry_point.rpartition(":")
    attr, _, _ = entry_point.partition(".")
    # TODO: handle 'extras' in entry_point generation
    # See https://github.com/bazel-contrib/rules_python/issues/1383
    # See https://packaging.python.org/en/latest/specifications/entry-points/

    shebang_prefix = f"{shebang}\n" if shebang else ""
    if template is not None:
        rendered = (
            template.read_text(encoding="utf-8")
            .replace("%shebang%", shebang_prefix)
            .replace("%module%", module)
            .replace("%attr%", attr)
            .replace("%entry_point%", entry_point)
        )
    else:
        rendered = _TEMPLATE.format(
            shebang=shebang_prefix,
            module=module,
            attr=attr,
            entry_point=entry_point,
        )
    with open(out, "w", encoding="utf-8") as f:
        f.write(rendered)


def _consume_subcommand(argv: Sequence[str]) -> list[str]:
    """Validate and strip the leading subcommand argument.

    Args:
        argv: Raw CLI arguments excluding `argv[0]`.

    Returns:
        Remaining arguments after the leading subcommand. Exits with code 0
        for help flags or code 1 for a missing or unknown subcommand.
    """
    prog = sys.argv[0]
    usage = f"Usage: {prog} {_SUBCOMMAND} [args...]"
    if not argv:
        print(usage, file=sys.stderr)
        sys.exit(1)
    subcommand = argv[0]
    if subcommand in ("-h", "--help", "help"):
        print(usage)
        sys.exit(0)
    if subcommand != _SUBCOMMAND:
        print(
            f"{_SUBCOMMAND}: error: unknown subcommand '{subcommand}'",
            file=sys.stderr,
        )
        print(usage, file=sys.stderr)
        sys.exit(1)
    return list(argv[1:])


def main(argv: Sequence[str] | None = None) -> None:
    raw_args = sys.argv[1:] if argv is None else argv
    sub_args = _consume_subcommand(raw_args)
    parser = argparse.ArgumentParser(
        prog=f"{sys.argv[0]} {_SUBCOMMAND}",
        description="console_script generator",
    )
    parser.add_argument(
        "--template",
        type=pathlib.Path,
        default=None,
        help="Path to the Python entrypoint template file.",
    )
    parser.add_argument(
        "--console-script",
        help="The console_script to generate the entry_point template for.",
    )
    parser.add_argument(
        "--console-script-guess",
        required=True,
        help="The string used for guessing the console_script if it is not provided.",
    )
    parser.add_argument(
        "--shebang",
        help="The shebang to use for the entry point python file.",
    )
    parser.add_argument(
        "entry_points",
        metavar="ENTRY_POINTS_TXT",
        type=pathlib.Path,
        help="The entry_points.txt within the dist-info of a PyPI wheel",
    )
    parser.add_argument(
        "out",
        type=pathlib.Path,
        metavar="OUT",
        help="The output file.",
    )
    args = parser.parse_args(sub_args)

    run(
        entry_points=args.entry_points,
        out=args.out,
        console_script=args.console_script,
        console_script_guess=args.console_script_guess,
        shebang=args.shebang,
        template=args.template,
    )


if __name__ == "__main__":
    main()
