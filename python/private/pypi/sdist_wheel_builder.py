"""Build a Python wheel (.whl) from an sdist archive in a Bazel build action.

Extracts an input `.tar.gz` (PEP 625, "Filename of a Source Distribution") or
legacy `.zip` sdist archive, applies optional
unified-diff patches, stages `build_deps` and PEP 517 bootstrap wheels onto
`PYTHONPATH`, builds the wheel in `--out-wheel-dir`, and copies it to
`--out-wheel-file`.

PEP 517 builds require a Python interpreter to import the `[build-backend]`
module and call Python hook functions (`build_wheel`, etc.) — backends like
`setuptools`, `hatchling`, `meson`, etc. are arbitrary third-party Python
code. Unlike pure file-processing tools in `shrubbery` (such as
`wheelmaker`, which just zips already-built files and metadata into a `.whl`
without compiling anything), a Rust wrapper here would still have to spawn
the exec Python interpreter to run the build backend anyway.

Usage:
    python3 -B sdist_wheel_builder.py --sdist path/to/pkg-1.0.tar.gz \\
        --out-wheel-dir path/to/pkg.whldir \\
        --out-wheel-file path/to/pkg.sdist_build.whl
"""

from __future__ import annotations

import argparse
import importlib.metadata
import os
import platform
import shlex
import shutil
import subprocess
import sys
import sysconfig
import tarfile
import zipfile
from pathlib import Path

from sdist_wheel_helpers import (
    apply_unified_patch,
    missing_build_backend_hint,
    sanitize_wheel_entry_path,
    scrub_bazel_env,
    single_wheel_in,
)


def _detect_host_os() -> str:
    if sys.platform.startswith("linux"):
        return "linux"
    if sys.platform == "darwin":
        return "macos"
    if sys.platform in ("win32", "cygwin", "msys"):
        return "windows"
    return sys.platform


def _detect_host_cpu() -> str:
    machine = platform.machine().lower()
    if not machine:
        # On Windows, platform.machine() relies on the PROCESSOR_ARCHITECTURE
        # environment variable, which Bazel's scrubbed action environment may
        # omit. Fall back to sysconfig.get_platform(), which is compiled into
        # the Python interpreter (e.g. "win-amd64", "win-arm64", "win32").
        plat = sysconfig.get_platform().lower()
        if plat == "win32":
            machine = "x86_32"
        elif "-" in plat:
            machine = plat.rsplit("-", 1)[-1]
    if machine in ("x86_64", "amd64"):
        return "x86_64"
    if machine in ("aarch64", "arm64", "arm64e"):
        return "aarch64"
    if machine in ("i386", "i686", "x86", "x86_32"):
        return "x86_32"
    if machine.startswith("arm"):
        return "arm"
    if machine in ("ppc64le", "ppc64", "ppc"):
        return "ppc"
    return machine


def _extract_sdist(sdist_path: Path, extract_dir: Path) -> Path:
    """Extract a `.tar.gz` (PEP 625) or legacy `.zip` sdist archive."""
    extract_dir.mkdir(parents=True, exist_ok=True)
    name = sdist_path.name
    if name.endswith(".zip"):
        with zipfile.ZipFile(sdist_path) as zf:
            for info in zf.infolist():
                parts = sanitize_wheel_entry_path(info.filename)
                if parts is None:
                    continue
                target_path = extract_dir / "/".join(parts)
                target_path.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info) as src_f, open(target_path, "wb") as dst_f:
                    shutil.copyfileobj(src_f, dst_f)
                unix_mode = (info.external_attr >> 16) & 0o777
                if unix_mode:
                    os.chmod(target_path, unix_mode | 0o600)
    elif name.endswith(".tar.gz"):
        with tarfile.open(sdist_path, "r:gz") as tf:
            try:
                tf.extractall(extract_dir, filter="data")
            except TypeError as exc:
                raise RuntimeError(
                    "Python interpreter does not support tarfile.extractall(filter='data'); "
                    "Python 3.11.4+ / 3.10.12+ is required"
                ) from exc
    else:
        raise ValueError(
            "Unsupported sdist archive format (expected '.tar.gz' per PEP 625 "
            f"or legacy '.zip'): {name!r}"
        )

    children = [p for p in extract_dir.iterdir() if not p.name.startswith(".")]
    if len(children) == 1 and children[0].is_dir():
        return children[0]
    return extract_dir


def _resolve_wheel_and_bootstrap_paths(
    prefix: Path,
    installed_wheel_dirs: list[str],
    raw_python_paths: list[str],
) -> tuple[list[str], list[str], list[Path]]:
    """Resolve `--installed-wheel-dir` and `--python-path` arguments."""
    wheel_py: list[str] = []
    bootstrap_py: list[str] = []
    bin_dirs: list[Path] = []
    for wd in installed_wheel_dirs:
        wd_abs = (prefix / wd).absolute()
        sp_abs = wd_abs / "site-packages"
        if sp_abs.is_dir():
            wheel_py.append(str(sp_abs))
            bin_abs = wd_abs / "bin"
            if bin_abs.is_dir():
                bin_dirs.append(bin_abs)
    for raw_p in raw_python_paths:
        bootstrap_py.append(str((prefix / raw_p).absolute()))
    return wheel_py, bootstrap_py, bin_dirs


def _stage_dep_files(
    deps_dir: Path,
    prefix: Path,
    workspace_name: str,
    import_roots: list[str],
    dep_files: list[str],
    existing_py_paths: list[str] | tuple[str, ...] = (),
) -> tuple[list[str], list[str]]:
    """Stage non-wheel `build_deps` files by runfiles path into `deps_dir`."""
    if not dep_files and not import_roots:
        return [], []
    if dep_files:
        deps_dir.mkdir(parents=True, exist_ok=True)
    ws = workspace_name.replace("\\", "/").strip("/") or "_main"
    staged_sources: dict[Path, Path] = {}

    for entry in dep_files:
        exec_rel, sep, short_rel = entry.partition("=")
        if not sep or not exec_rel or not short_rel:
            continue
        src_abs = (prefix / exec_rel).absolute()
        norm_short = short_rel.replace("\\", "/").lstrip("/")
        runfiles_rel = (
            norm_short[3:] if norm_short.startswith("../") else f"{ws}/{norm_short}"
        )
        parts = sanitize_wheel_entry_path(runfiles_rel)
        if not parts:
            continue
        dest_path = deps_dir.joinpath(*parts)
        src_resolved = src_abs.resolve()
        prev_src = staged_sources.get(dest_path)
        if prev_src is not None:
            if prev_src != src_resolved:
                raise ValueError(
                    f"Conflicting build_deps files map to the same path "
                    f"'{runfiles_rel}': '{prev_src}' vs '{src_resolved}'"
                )
            continue
        staged_sources[dest_path] = src_resolved
        dest_path.parent.mkdir(parents=True, exist_ok=True)
        if not dest_path.exists() and not dest_path.is_symlink():
            try:
                dest_path.symlink_to(src_abs)
            except OSError:
                shutil.copy2(src_abs, dest_path)

    norm_roots = [
        imp.replace("\\", "/").strip("/")
        for imp in import_roots
        if imp.replace("\\", "/").strip("/")
    ]
    existing_norm = [p.replace("\\", "/").rstrip("/") for p in existing_py_paths]
    matched_roots: list[str] = []
    unmatched_roots: list[tuple[str, Path]] = []
    site_pkg_imports: list[str] = []
    first_party_imports: list[str] = []

    for norm_imp in norm_roots:
        imp_dir = (deps_dir / norm_imp).absolute()
        if imp_dir.is_dir():
            matched_roots.append(norm_imp)
            imp_str = str(imp_dir)
            if norm_imp == "site-packages" or norm_imp.endswith("/site-packages"):
                if imp_str not in site_pkg_imports:
                    site_pkg_imports.append(imp_str)
            elif imp_str not in first_party_imports:
                first_party_imports.append(imp_str)
        else:
            unmatched_roots.append((norm_imp, imp_dir))

    for norm_imp, imp_dir in unmatched_roots:
        # In venvs_site_packages=yes mode, py_library populates PyInfo.imports with
        # raw unprefixed imports alongside the resolved PyInfo.venv_symlinks root.
        if any(m.endswith(f"/{norm_imp}") for m in matched_roots):
            continue
        # Transitive PyInfo.imports from a py_library depending on an installed wheel
        # or bootstrap library are already present in existing_py_paths.
        rel_imp = norm_imp[len(ws) + 1 :] if norm_imp.startswith(f"{ws}/") else norm_imp
        if "/" in rel_imp and any(ep.endswith(f"/{rel_imp}") for ep in existing_norm):
            continue
        raise ValueError(
            f"Import root '{norm_imp}' does not exist under staged build_deps ({imp_dir})"
        )

    ws_dir = (deps_dir / ws).absolute()
    if ws_dir.is_dir() and str(ws_dir) not in first_party_imports:
        first_party_imports.append(str(ws_dir))

    return site_pkg_imports, first_party_imports


def _populate_scratch_bin_dir(
    scratch_bin_dir: Path,
    build_python: str,
    bin_dirs: list[Path],
    python_paths: list[str],
    *,
    is_windows: bool | None = None,
) -> None:
    """Create a tool bin directory containing python3/python and build_deps console scripts."""
    scratch_bin_dir.mkdir(parents=True, exist_ok=True)
    build_py_abs = Path(build_python).absolute()
    if is_windows is None:
        is_windows = sys.platform == "win32"

    alias_names = (
        ("python.exe", "pythonw.exe", "python3.exe", "python", "python3")
        if is_windows
        else ("python3", "python")
    )
    for link_name in alias_names:
        dest = scratch_bin_dir / link_name
        if not dest.exists() and not dest.is_symlink():
            try:
                dest.symlink_to(build_py_abs)
            except OSError:
                shutil.copy2(build_py_abs, dest)

    for bd_abs in bin_dirs:
        for item in sorted(bd_abs.iterdir()):
            if not item.is_file():
                continue
            dest = scratch_bin_dir / item.name
            if dest.exists():
                continue
            shutil.copy2(item, dest)
            # Avoid external `dirname` in copied POSIX shell launchers when PATH
            # is restricted under a hermetic C++ toolchain. Read only a bounded
            # first line so large compiled binaries (e.g. cmake, ninja) are skipped.
            if not is_windows:
                try:
                    with open(dest, "rb") as f:
                        first_line = f.readline(128).rstrip()
                except OSError:
                    first_line = b""
                if first_line.startswith(b"#!") and first_line.endswith(
                    (b"/sh", b" sh", b"/bash", b" bash")
                ):
                    raw = dest.read_bytes()
                    if b'$(dirname "$0")' in raw:
                        dest.write_bytes(raw.replace(b'$(dirname "$0")', b"${0%/*}"))
            os.chmod(dest, os.stat(dest).st_mode | 0o755)

    for dist in importlib.metadata.distributions(path=python_paths):
        for ep in dist.entry_points:
            if ep.group not in ("console_scripts", "gui_scripts"):
                continue
            module_name, sep, attr_name = (
                ep.value.partition("[")[0].strip().partition(":")
            )
            if not sep or not module_name or not attr_name:
                continue
            if is_windows:
                # Note: CreateProcess only appends .exe, so subprocess.run(["tool"])
                # without shell=True will not find .bat launchers.
                bat_dest = scratch_bin_dir / f"{ep.name}.bat"
                py_dest = scratch_bin_dir / f"{ep.name}-script.py"
                if bat_dest.exists():
                    continue
                with open(py_dest, "w", encoding="utf-8", newline="\n") as f:
                    f.write(
                        f"import re, sys\nfrom {module_name.strip()} import {attr_name.strip()}\n"
                        "if __name__ == '__main__':\n"
                        "    sys.argv[0] = re.sub(r'(-script\\.pyw|\\.exe)?$', '', sys.argv[0])\n"
                        f"    sys.exit({attr_name.strip()}())\n"
                    )
                with open(bat_dest, "w", encoding="utf-8", newline="\r\n") as f:
                    escaped_py = str(build_py_abs).replace("%", "%%")
                    f.write(f'@echo off\n"{escaped_py}" "%~dpn0-script.py" %*\n')
            else:
                dest = scratch_bin_dir / ep.name
                if dest.exists():
                    continue
                with open(dest, "w", encoding="utf-8", newline="\n") as f:
                    f.write(
                        "#!/bin/sh\n"
                        f"'''exec' {shlex.quote(str(build_py_abs))} \"$0\" \"$@\"\n"
                        "' '''\n"
                        f"import re, sys\nfrom {module_name.strip()} import {attr_name.strip()}\n"
                        "if __name__ == '__main__':\n"
                        "    sys.argv[0] = re.sub(r'(-script\\.pyw|\\.exe)?$', '', sys.argv[0])\n"
                        f"    sys.exit({attr_name.strip()}())\n"
                    )
                os.chmod(dest, 0o755)


def _get_macos_sysroot_cflag() -> str:
    """Query macOS SDK path via xcrun for python-build-standalone compatibility."""
    if sys.platform == "darwin":
        xcrun = shutil.which("xcrun")
        if xcrun:
            proc = subprocess.run(
                [xcrun, "--show-sdk-path"],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                return f"-isysroot {proc.stdout.strip()}"
    return ""


def _resolve_tool(prefix: Path, raw: str) -> str:
    """Resolve an execroot-relative tool path to an absolute path when it exists."""
    if not raw or os.path.isabs(raw):
        return raw
    candidate = (prefix / raw).absolute()
    return str(candidate) if candidate.exists() else raw


def _absolutize_flag(prefix: Path, flag: str) -> str:
    """Turn execroot-relative paths in a compiler/linker flag into absolute paths."""
    if flag.startswith("-Wl,"):
        parts = flag[4:].split(",")
        new_parts = []
        for p in parts:
            if (
                p.startswith("-L")
                and len(p) > 2
                and not os.path.isabs(p[2:])
                and (prefix / p[2:]).exists()
            ):
                new_parts.append("-L" + str((prefix / p[2:]).absolute()))
            elif p.startswith("-") and "=" in p:
                key, _, rel = p.partition("=")
                if "/" in rel and not os.path.isabs(rel) and (prefix / rel).exists():
                    new_parts.append(f"{key}={str((prefix / rel).absolute())}")
                else:
                    new_parts.append(p)
            elif (
                p
                and not p.startswith("-")
                and not os.path.isabs(p)
                and (prefix / p).exists()
            ):
                new_parts.append(str((prefix / p).absolute()))
            else:
                new_parts.append(p)
        return "-Wl," + ",".join(new_parts)
    for opt in ("--sysroot=", "-resource-dir=", "-isystem", "-I", "-L", "-B"):
        if flag.startswith(opt) and len(flag) > len(opt):
            rel = flag[len(opt) :]
            if not os.path.isabs(rel) and (prefix / rel).exists():
                return opt + str((prefix / rel).absolute())
            return flag
    if flag.startswith("-") and "=" in flag:
        key, _, rel = flag.partition("=")
        if "/" in rel and not os.path.isabs(rel) and (prefix / rel).exists():
            return f"{key}={str((prefix / rel).absolute())}"
    if (
        flag
        and not flag.startswith("-")
        and not os.path.isabs(flag)
        and (prefix / flag).exists()
    ):
        return str((prefix / flag).absolute())
    return flag


def _absolutize_flags(prefix: Path, flags: list[str]) -> list[str]:
    """Absolutize execroot-relative paths in a flag sequence, keeping macro operands intact."""
    out: list[str] = []
    prev = ""
    for flag in flags:
        if prev in ("-D", "-U"):
            out.append(flag)
        else:
            out.append(_absolutize_flag(prefix, flag))
        prev = flag
    return out


def _is_pure_python_wheel(wheel_path: Path) -> bool:
    """Return True if wheel_path has PEP 427 platform-independent tags (*-none-any.whl)."""
    if wheel_path.suffix != ".whl":
        return False
    parts = wheel_path.stem.split("-")
    # PEP 427: {distribution}-{version}(-{build tag})?-{python tag}-{abi tag}-{platform tag}.whl
    if len(parts) < 5:
        return False
    return parts[-2] == "none" and parts[-1] == "any"


def _validate_built_wheel(
    built_whl: Path,
    *,
    is_cross: bool,
    target_os: str,
    target_cpu: str,
    host_os: str,
    host_cpu: str,
) -> None:
    """Reject platform-specific wheels built on a mismatched host platform."""
    if is_cross and not _is_pure_python_wheel(built_whl):
        built_whl.unlink(missing_ok=True)
        raise RuntimeError(
            f"Target platform (os={target_os or 'any'}, cpu={target_cpu or 'any'}) "
            f"differs from host (os={host_os}, cpu={host_cpu}); "
            "the default sdist builder only supports cross-platform builds for "
            f"pure-Python (*-none-any.whl) wheels, but built '{built_whl.name}'."
        )


def _sanitize_compile_flags(flags: list[str], ldflags: list[str]) -> list[str]:
    """Prefer the link-action resource-dir when present."""
    link_resource_dirs = [f for f in ldflags if f.startswith("-resource-dir=")]
    if not link_resource_dirs:
        return list(flags)
    return [
        link_resource_dirs[-1] if f.startswith("-resource-dir=") else f for f in flags
    ]


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build a wheel from an sdist archive into a TreeArtifact directory.",
        fromfile_prefix_chars="@",
    )
    parser.add_argument("--sdist", type=Path, required=True)
    parser.add_argument("--wheel-dir", type=Path, required=True)
    parser.add_argument("--out-wheel-file", type=Path, default=None)
    parser.add_argument("--workspace-name", default="_main")
    parser.add_argument(
        "--installed-wheel-dir",
        action="append",
        dest="installed_wheel_dirs",
        default=[],
    )
    parser.add_argument(
        "--python-path",
        action="append",
        dest="python_paths",
        default=[],
    )
    parser.add_argument(
        "--import-root",
        action="append",
        dest="import_roots",
        default=[],
    )
    parser.add_argument(
        "--dep-file",
        action="append",
        dest="dep_files",
        default=[],
    )
    parser.add_argument(
        "--config-setting",
        action="append",
        dest="config_settings",
        default=[],
    )
    parser.add_argument(
        "--env",
        action="append",
        dest="env_vars",
        default=[],
    )
    parser.add_argument(
        "--patch",
        action="append",
        dest="patches",
        default=[],
    )
    parser.add_argument(
        "--add-libdir-to-library-search-path",
        action="store_true",
        default=False,
    )
    parser.add_argument("--target-os", default="")
    parser.add_argument("--target-cpu", default="")
    parser.add_argument("--target-python-version", default="")
    parser.add_argument("--cc", default="")
    parser.add_argument("--cxx", default="")
    parser.add_argument("--ar", default="")
    parser.add_argument("--cflag", action="append", dest="cflags", default=[])
    parser.add_argument("--cxxflag", action="append", dest="cxxflags", default=[])
    parser.add_argument("--ldflag", action="append", dest="ldflags", default=[])
    parser.add_argument("--sysroot", default="")
    parser.add_argument(
        "--target-python-include",
        action="append",
        dest="target_python_includes",
        default=[],
    )
    args = parser.parse_args()

    host_os = _detect_host_os()
    host_cpu = _detect_host_cpu()
    is_cross = bool(
        (args.target_os and args.target_os != host_os)
        or (args.target_cpu and args.target_cpu != host_cpu)
    )
    host_py_ver = f"{sys.version_info.major}.{sys.version_info.minor}"
    if args.target_python_version and args.target_python_version != host_py_ver:
        raise RuntimeError(
            f"Target Python version ({args.target_python_version}) differs from "
            f"build Python interpreter ({host_py_ver}); py_sdist_wheel requires "
            "matching major.minor versions."
        )

    prefix = Path.cwd().absolute()
    sdist_abs = (prefix / args.sdist).absolute()
    wheel_dir_abs = (prefix / args.wheel_dir).absolute()
    wheel_dir_abs.mkdir(parents=True, exist_ok=True)

    wheel_py_paths, bootstrap_py_paths, bin_dirs = _resolve_wheel_and_bootstrap_paths(
        prefix,
        args.installed_wheel_dirs,
        args.python_paths,
    )

    orig_env = scrub_bazel_env(os.environ.copy())
    build_python = sys.executable

    scratch_dir = (wheel_dir_abs.parent / f"_{wheel_dir_abs.name}_tmp").absolute()
    shutil.rmtree(scratch_dir, ignore_errors=True)

    try:
        home_dir = scratch_dir / "home"
        work_tmp_dir = scratch_dir / "tmp"
        scratch_bin_dir = scratch_dir / "bin"
        home_dir.mkdir(parents=True, exist_ok=True)
        work_tmp_dir.mkdir(parents=True, exist_ok=True)

        site_pkg_imports, first_party_imports = _stage_dep_files(
            deps_dir=scratch_dir / "deps",
            prefix=prefix,
            workspace_name=args.workspace_name,
            import_roots=args.import_roots,
            dep_files=args.dep_files,
            existing_py_paths=[
                *wheel_py_paths,
                *(f"{bp}/site-packages" for bp in bootstrap_py_paths),
            ],
        )
        for sp in site_pkg_imports:
            sibling_bin = Path(sp).parent / "bin"
            if sibling_bin.is_dir() and sibling_bin not in bin_dirs:
                bin_dirs.append(sibling_bin)

        resolved_python_paths = [
            *wheel_py_paths,
            *site_pkg_imports,
            *bootstrap_py_paths,
            *first_party_imports,
        ]

        _populate_scratch_bin_dir(
            scratch_bin_dir=scratch_bin_dir,
            build_python=build_python,
            bin_dirs=bin_dirs,
            python_paths=resolved_python_paths,
        )

        sdist_root = _extract_sdist(sdist_abs, scratch_dir / "src")
        for item in args.patches:
            raw_path, _, raw_strip = item.rpartition(":")
            apply_unified_patch(
                sdist_root,
                (prefix / Path(raw_path)).absolute(),
                strip=int(raw_strip),
            )

        env = dict(orig_env)
        env["PYTHONHASHSEED"] = "0"
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env.setdefault("SOURCE_DATE_EPOCH", "315532800")
        env["HOME"] = str(home_dir)
        env["TMPDIR"] = str(work_tmp_dir)
        env["TEMP"] = str(work_tmp_dir)
        env["TMP"] = str(work_tmp_dir)

        c_remap_flag = f"-ffile-prefix-map={scratch_dir}=."
        for flag_var in ("CFLAGS", "CXXFLAGS"):
            env[flag_var] = (
                f"{env[flag_var]} {c_remap_flag}" if env.get(flag_var) else c_remap_flag
            )

        rust_remap_flag = f"--remap-path-prefix={scratch_dir}=."
        env["RUSTFLAGS"] = (
            f"{env['RUSTFLAGS']} {rust_remap_flag}"
            if env.get("RUSTFLAGS")
            else rust_remap_flag
        )

        cc_bin = _resolve_tool(prefix, args.cc) if not is_cross else ""
        cxx_bin = _resolve_tool(prefix, args.cxx) if not is_cross else ""
        ar_bin = _resolve_tool(prefix, args.ar) if not is_cross else ""
        if cc_bin:
            env["CC"] = cc_bin
        if cxx_bin:
            env["CXX"] = cxx_bin
        if ar_bin:
            env["AR"] = ar_bin
        if not is_cross and args.sysroot:
            sysroot_abs = _resolve_tool(prefix, args.sysroot)
            for var in ("CFLAGS", "CXXFLAGS", "LDFLAGS"):
                env[var] = (
                    f"{env[var]} --sysroot={sysroot_abs}"
                    if env.get(var)
                    else f"--sysroot={sysroot_abs}"
                )

        # Because pip wheel runs with cwd=sdist_root (`scratch_dir/src/...`)
        # rather than the Bazel execroot, any execroot-relative paths
        # (`external/...`) in those flags need to be turned into absolute
        # paths (`prefix / ...`).
        if not is_cross:
            for var, raw_flags in (
                ("CFLAGS", _sanitize_compile_flags(args.cflags, args.ldflags)),
                ("CXXFLAGS", _sanitize_compile_flags(args.cxxflags, args.ldflags)),
                ("LDFLAGS", [f for f in args.ldflags if f != "-shared"]),
            ):
                if raw_flags:
                    resolved = " ".join(
                        shlex.quote(f) for f in _absolutize_flags(prefix, raw_flags)
                    )
                    env[var] = f"{env[var]} {resolved}" if env.get(var) else resolved

        cppflags: list[str] = [env["CPPFLAGS"]] if env.get("CPPFLAGS") else []
        if not is_cross and args.target_python_includes:
            # Use -isystem so warnings inside Python.h don't fail -Werror builds.
            # Note: GCC/Clang search -I before -isystem, so backends (e.g.
            # setuptools) that pass -I for the exec interpreter's headers take
            # precedence if a custom py_cc_toolchain provides different headers.
            for inc in args.target_python_includes:
                inc_abs = str((prefix / inc).absolute())
                cppflags.append(f"-isystem {shlex.quote(inc_abs)}")
        elif not is_cross:
            include_dir = sysconfig.get_path("include") or ""
            if include_dir and os.path.isdir(include_dir):
                cppflags.append(f"-isystem {shlex.quote(include_dir)}")
        sysroot_flag = _get_macos_sysroot_cflag()
        if (
            sysroot_flag
            and "-isysroot" not in env.get("CPPFLAGS", "")
            and "-isysroot" not in env.get("CFLAGS", "")
        ):
            cppflags.append(sysroot_flag)
        if cppflags:
            env["CPPFLAGS"] = " ".join(cppflags)

        env["PYTHONPATH"] = os.pathsep.join(resolved_python_paths)
        path_entries = [str(scratch_bin_dir)]
        if sys.platform == "win32":
            # Ensure Windows DLL loader can find runtime DLLs (python3*.dll,
            # vcruntime*.dll) if interpreter aliases were copied rather than
            # symlinked into scratch_bin_dir.
            build_py_dir = str(Path(build_python).absolute().parent)
            if build_py_dir not in path_entries:
                path_entries.append(build_py_dir)
        for tool_bin in (cc_bin, cxx_bin, ar_bin):
            if tool_bin and os.path.isabs(tool_bin):
                tool_dir = str(Path(tool_bin).parent)
                if tool_dir not in path_entries:
                    path_entries.append(tool_dir)
        orig_path = env.get("PATH", "")
        if orig_path:
            path_entries.append(orig_path)
        env["PATH"] = os.pathsep.join(path_entries)

        if args.add_libdir_to_library_search_path:
            libdir_flag = f"-L{sys.exec_prefix}/lib"
            env["LDFLAGS"] = (
                f"{env['LDFLAGS']} {libdir_flag}" if env.get("LDFLAGS") else libdir_flag
            )

        for item in args.env_vars:
            k, sep, v = item.partition("=")
            if not sep or not k:
                raise ValueError(f"Invalid --env entry '{item}', expected KEY=VALUE")
            env[k] = v

        pip_config_args = [f"--config-settings={cs}" for cs in args.config_settings]

        cmd = [
            build_python,
            "-m",
            "pip",
            "--isolated",
            "--no-cache-dir",
            "wheel",
            "--no-deps",
            "--no-index",
            "--no-build-isolation",
            "--check-build-dependencies",
            "--wheel-dir",
            str(wheel_dir_abs),
            *pip_config_args,
            str(sdist_root.absolute()),
        ]
        result = subprocess.run(
            cmd,
            env=env,
            cwd=str(sdist_root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        if result.returncode != 0:
            hint = ""
            if (
                "Some build dependencies" in result.stdout
                and "are missing" in result.stdout
            ):
                hint = (
                    "\nHint: Ensure the missing build requirements are present in your "
                    "pip requirements lockfile / hub or specify them via "
                    "'sdist_build_deps' (pip.whl_mods / package_annotation) or "
                    "'py_sdist_wheel.build_deps'."
                )
            else:
                hint = missing_build_backend_hint(result.stdout)
            sys.stderr.write(
                f"Failed to build wheel from sdist '{args.sdist}':\n{result.stdout}{hint}\n"
            )
            sys.exit(result.returncode)
    finally:
        shutil.rmtree(scratch_dir, ignore_errors=True)

    built_whl = single_wheel_in(wheel_dir_abs)
    _validate_built_wheel(
        built_whl,
        is_cross=is_cross,
        target_os=args.target_os,
        target_cpu=args.target_cpu,
        host_os=host_os,
        host_cpu=host_cpu,
    )
    if args.out_wheel_file is not None:
        out_whl_abs = (prefix / args.out_wheel_file).absolute()
        if out_whl_abs.exists() or out_whl_abs.is_symlink():
            out_whl_abs.unlink()
        try:
            os.link(built_whl, out_whl_abs)
        except OSError:
            shutil.copy2(built_whl, out_whl_abs)


if __name__ == "__main__":
    main()
