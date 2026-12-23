#!/usr/bin/env python3
"""Profile Buildroot rootfs size by package, file, and directory.

The tool reads Buildroot's ``packages-file-list.txt`` (or per-package
``.files-list.txt`` files) to attribute files in ``output/target`` or
``output/images/rootfs.tar`` to packages.

Only regular-file data is counted. Symlinks and directories are reported but
add 0 bytes. Hard-linked files are counted once.
"""

from __future__ import annotations

import argparse
import json
import os
import posixpath
import stat
import sys
import tarfile
from collections import Counter
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

UNATTRIBUTED = "(unattributed)"
AUTO_TAR = "\0auto-rootfs-tar"


def human_size(num: int) -> str:
    """Return a compact binary-unit size string."""
    if num < 1024:
        return f"{num} B"
    value = float(num)
    units = ("KiB", "MiB", "GiB", "TiB", "PiB")
    for unit in units:
        value /= 1024.0
        if value < 1024.0 or unit == units[-1]:
            return f"{value:.1f} {unit}"
    return f"{num} B"  # pragma: no cover


def normalize_path(path: str) -> Optional[str]:
    """Normalize a rootfs-relative path to a slash-free-leading form."""
    path = path.strip()
    if not path:
        return None
    while path.startswith("./"):
        path = path[2:]
    path = path.lstrip("/")
    if not path:
        return None
    path = posixpath.normpath(path)
    if path in ("", ".") or path == ".." or path.startswith("../"):
        return None
    return path


def discover_output_dir(explicit: Optional[Path]) -> Path:
    """Find the Buildroot output directory containing target/build/images."""
    if explicit is not None:
        candidate = explicit.expanduser().resolve()
        if not candidate.is_dir():
            raise SystemExit(f"error: Buildroot output directory does not exist: {candidate}")
        return candidate

    script_repo = Path(__file__).resolve().parent.parent
    bases = [script_repo, Path.cwd().resolve()]
    patterns = (
        "output/boards/*/build/buildroot/buildroot-*/output",
        "sysdrv/source/buildroot/buildroot-*/output",
        "sysdrv/source/buildroot/*/output",
        "buildroot-*/output",
    )
    candidates: List[Path] = []
    seen = set()
    for base in bases:
        for pattern in patterns:
            for path in base.glob(pattern):
                try:
                    resolved = path.resolve()
                except OSError:
                    continue
                if resolved in seen:
                    continue
                if not resolved.is_dir():
                    continue
                if any(
                    (
                        (resolved / "target").is_dir(),
                        (resolved / "build" / "packages-file-list.txt").is_file(),
                        (resolved / "images" / "rootfs.tar").is_file(),
                    )
                ):
                    seen.add(resolved)
                    candidates.append(resolved)

    if not candidates:
        raise SystemExit(
            "error: could not auto-detect the Buildroot output directory; "
            "pass OUTPUT_DIR or --output-dir DIR"
        )

    def rank(path: Path) -> Tuple[int, int, float, str]:
        has_target = int((path / "target").is_dir())
        has_file_list = int((path / "build" / "packages-file-list.txt").is_file())
        try:
            mtime = (path / "images" / "rootfs.tar").stat().st_mtime
        except OSError:
            try:
                mtime = path.stat().st_mtime
            except OSError:
                mtime = 0.0
        return (has_target, has_file_list, mtime, str(path))

    return max(candidates, key=rank)


def resolve_output_dir(args: argparse.Namespace) -> Path:
    if args.output_dir is not None and args.output_opt is not None:
        a = args.output_dir.expanduser().resolve()
        b = args.output_opt.expanduser().resolve()
        if a != b:
            raise SystemExit("error: specify either OUTPUT_DIR or --output-dir, not both")
        explicit = args.output_opt
    else:
        explicit = args.output_opt or args.output_dir

    if explicit is not None:
        return discover_output_dir(explicit)

    # If a custom tar was given under .../output/images/rootfs.tar, infer the
    # corresponding output directory when possible.
    tar_arg = args.rootfs_tar
    if tar_arg and tar_arg != AUTO_TAR:
        tar_path = Path(tar_arg).expanduser()
        if tar_path.parent.name == "images":
            inferred = tar_path.parent.parent
            if inferred.is_dir():
                return inferred.resolve()

    return discover_output_dir(None)


def parse_file_list(path: Path) -> Dict[str, str]:
    """Parse a Buildroot package file list into {rootfs-relative path: package}."""
    owners: Dict[str, str] = {}
    with path.open("r", encoding="utf-8", errors="surrogateescape") as handle:
        for raw_line in handle:
            line = raw_line.rstrip("\r\n")
            if not line or "," not in line:
                continue
            package, raw_path = line.split(",", 1)
            package = package.strip()
            norm = normalize_path(raw_path)
            if not package or norm is None:
                continue
            # Buildroot normally emits each path once. Keep the first owner if a
            # duplicate ever appears so results stay deterministic.
            owners.setdefault(norm, package)
    return owners


def load_owners(
    output_dir: Path, explicit_file_list: Optional[Path]
) -> Tuple[Dict[str, str], Optional[str]]:
    """Load package ownership map and return a display label for its source."""
    if explicit_file_list is not None:
        path = explicit_file_list.expanduser().resolve()
        if not path.is_file():
            raise SystemExit(f"error: package file list not found: {path}")
        return parse_file_list(path), str(path)

    consolidated = output_dir / "build" / "packages-file-list.txt"
    if consolidated.is_file():
        return parse_file_list(consolidated), str(consolidated)

    per_packages = sorted((output_dir / "build").glob("*/.files-list.txt"))
    if per_packages:
        owners: Dict[str, str] = {}
        for path in per_packages:
            for rel, package in parse_file_list(path).items():
                owners.setdefault(rel, package)
        return owners, str(output_dir / "build" / "*" / ".files-list.txt")

    return {}, None


def collect_from_target(target: Path) -> Tuple[List[Tuple[str, int]], Dict[str, int]]:
    """Walk output/target and return (regular files, non-size counters)."""
    files: List[Tuple[str, int]] = []
    counters = {
        "symlinks": 0,
        "hardlink_duplicates": 0,
        "hardlink_dedup_bytes": 0,
        "special_entries": 0,
    }
    seen_inodes: Dict[Tuple[int, int], str] = {}
    stack: List[Tuple[Path, str]] = [(target, "")]

    while stack:
        directory, rel_dir = stack.pop()
        try:
            with os.scandir(directory) as iterator:
                entries = sorted(iterator, key=lambda entry: entry.name)
        except OSError as exc:
            print(f"warning: cannot scan {directory}: {exc}", file=sys.stderr)
            continue

        subdirs: List[Tuple[Path, str]] = []
        for entry in entries:
            rel = f"{rel_dir}/{entry.name}" if rel_dir else entry.name
            try:
                info = entry.stat(follow_symlinks=False)
            except OSError as exc:
                print(f"warning: cannot stat {entry.path}: {exc}", file=sys.stderr)
                continue

            mode = info.st_mode
            if stat.S_ISLNK(mode):
                counters["symlinks"] += 1
            elif stat.S_ISDIR(mode):
                subdirs.append((Path(entry.path), rel))
            elif stat.S_ISREG(mode):
                if info.st_nlink > 1:
                    key = (info.st_dev, info.st_ino)
                    if key in seen_inodes:
                        counters["hardlink_duplicates"] += 1
                        counters["hardlink_dedup_bytes"] += info.st_size
                        continue
                    seen_inodes[key] = rel
                files.append((rel, int(info.st_size)))
            else:
                counters["special_entries"] += 1

        stack.extend(reversed(subdirs))

    return files, counters


def collect_from_tar(tar_path: Path) -> Tuple[List[Tuple[str, int]], Dict[str, int]]:
    """Read a rootfs tar archive and return (regular files, counters)."""
    files: List[Tuple[str, int]] = []
    counters = {
        "symlinks": 0,
        "hardlink_duplicates": 0,
        "hardlink_dedup_bytes": 0,
        "special_entries": 0,
    }
    try:
        with tarfile.open(tar_path, mode="r:*") as archive:
            for member in archive:
                rel = normalize_path(member.name)
                if rel is None or member.isdir():
                    continue
                if member.issym():
                    counters["symlinks"] += 1
                elif member.islnk():
                    # The first file in a hard-link group is a regular entry;
                    # tar link entries themselves store no data.
                    counters["hardlink_duplicates"] += 1
                elif member.isfile():
                    files.append((rel, int(member.size)))
                else:
                    counters["special_entries"] += 1
    except (OSError, tarfile.TarError) as exc:
        raise SystemExit(f"error: cannot read rootfs tar {tar_path}: {exc}")

    return files, counters


def build_report(
    *,
    source_kind: str,
    source_path: Path,
    owners: Dict[str, str],
    file_list_label: Optional[str],
    files: Sequence[Tuple[str, int]],
    counters: Dict[str, int],
    dir_depth: int,
) -> dict:
    package_sizes: Counter = Counter()
    package_files: Counter = Counter()
    directory_sizes: Counter = Counter()
    directory_files: Counter = Counter()
    file_rows: List[dict] = []

    for rel, size in files:
        package = owners.get(rel, UNATTRIBUTED)
        package_sizes[package] += size
        package_files[package] += 1

        parts = rel.split("/")
        dirs = parts[:-1]
        if dirs:
            directory = "/" + "/".join(dirs[:dir_depth])
        else:
            directory = "/"
        directory_sizes[directory] += size
        directory_files[directory] += 1

        file_rows.append(
            {
                "path": "/" + rel,
                "size": size,
                "package": package,
            }
        )

    total_size = sum(size for _, size in files)
    package_rows = [
        {
            "package": package,
            "size": size,
            "files": package_files[package],
        }
        for package, size in package_sizes.items()
    ]
    package_rows.sort(key=lambda row: (-row["size"], row["package"]))

    directory_rows = [
        {
            "directory": directory,
            "size": size,
            "files": directory_files[directory],
        }
        for directory, size in directory_sizes.items()
    ]
    directory_rows.sort(key=lambda row: (-row["size"], row["directory"]))

    file_rows.sort(key=lambda row: (-row["size"], row["path"]))

    return {
        "version": 1,
        "source": {
            "kind": source_kind,
            "path": str(source_path),
        },
        "file_list": {
            "path": file_list_label,
            "paths": len(owners),
            "packages": len(set(owners.values())),
        },
        "total_size": total_size,
        "total_size_human": human_size(total_size),
        "regular_files": len(files),
        "symlinks": counters["symlinks"],
        "hardlink_duplicates": counters["hardlink_duplicates"],
        "hardlink_dedup_bytes": counters["hardlink_dedup_bytes"],
        "special_entries": counters["special_entries"],
        "unattributed": {
            "files": package_files.get(UNATTRIBUTED, 0),
            "size": package_sizes.get(UNATTRIBUTED, 0),
        },
        "dir_depth": dir_depth,
        "packages": package_rows,
        "files": file_rows,
        "directories": directory_rows,
    }


def _limit(rows: Sequence[dict], top: int) -> Sequence[dict]:
    if top == 0:
        return rows
    return rows[:top]


def _print_table(headers: Sequence[str], rows: Iterable[Sequence[str]], right_align: Sequence[int]) -> None:
    table = [list(map(str, headers))]
    table.extend([list(map(str, row)) for row in rows])
    if len(table) == 1:
        return
    widths = [
        max(len(row[col]) for row in table)
        for col in range(len(headers))
    ]
    right = set(right_align)

    def fmt(row: Sequence[str]) -> str:
        cells = []
        for idx, cell in enumerate(row):
            if idx in right:
                cells.append(cell.rjust(widths[idx]))
            else:
                cells.append(cell.ljust(widths[idx]))
        return "  " + "  ".join(cells).rstrip()

    print(fmt(table[0]))
    print(fmt(["-" * width for width in widths]))
    for row in table[1:]:
        print(fmt(row))


def print_text(report: dict, top: int) -> None:
    source = report["source"]
    source_type = "directory" if source["kind"] == "target" else "tar archive"
    file_list = report["file_list"]

    print("Buildroot size profile")
    print(f"  Source:       {source['path']} ({source_type})")
    if file_list["path"]:
        print(
            "  File list:    "
            f"{file_list['path']} ({file_list['paths']} paths, {file_list['packages']} packages)"
        )
    else:
        print("  File list:    not found (all files attributed to (unattributed))")
    print(
        f"  Total size:   {report['total_size_human']} "
        f"({report['total_size']:,} bytes) in {report['regular_files']:,} regular files"
    )
    details = [
        f"symlinks: {report['symlinks']:,}",
        f"special: {report['special_entries']:,}",
    ]
    if report["hardlink_duplicates"]:
        details.append(
            f"deduplicated hardlinks: {report['hardlink_duplicates']:,} "
            f"({human_size(report['hardlink_dedup_bytes'])})"
        )
    print("  Not counted:  " + ", ".join(details))
    unattributed = report["unattributed"]
    if unattributed["files"]:
        print(
            "  Unattributed: "
            f"{human_size(unattributed['size'])} in {unattributed['files']:,} files"
        )

    total = report["total_size"] or 1

    print()
    package_rows = _limit(report["packages"], top)
    suffix = "all" if top == 0 else f"top {len(package_rows)} of {len(report['packages'])}"
    print(f"Top packages by size ({suffix})")
    _print_table(
        ("Package", "Size", "Share", "Files"),
        (
            (
                row["package"],
                human_size(row["size"]),
                f"{row['size'] * 100.0 / total:.1f}%",
                f"{row['files']:,}",
            )
            for row in package_rows
        ),
        right_align=(1, 2, 3),
    )

    print()
    file_rows = _limit(report["files"], top)
    suffix = "all" if top == 0 else f"top {len(file_rows)} of {len(report['files'])}"
    print(f"Top files by size ({suffix})")
    _print_table(
        ("Size", "Package", "Path"),
        (
            (
                human_size(row["size"]),
                row["package"],
                row["path"],
            )
            for row in file_rows
        ),
        right_align=(0,),
    )

    print()
    directory_rows = _limit(report["directories"], top)
    suffix = (
        "all"
        if top == 0
        else f"top {len(directory_rows)} of {len(report['directories'])}"
    )
    print(f"Directories by size (depth {report['dir_depth']}, {suffix})")
    _print_table(
        ("Directory", "Size", "Share", "Files"),
        (
            (
                row["directory"],
                human_size(row["size"]),
                f"{row['size'] * 100.0 / total:.1f}%",
                f"{row['files']:,}",
            )
            for row in directory_rows
        ),
        right_align=(1, 2, 3),
    )


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Profile Buildroot output size by package, file, and directory.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Examples:\n"
            "  %(prog)s\n"
            "  %(prog)s --top 30\n"
            "  %(prog)s --rootfs-tar\n"
            "  %(prog)s --rootfs-tar /path/to/rootfs.tar --json\n"
            "  %(prog)s /path/to/buildroot/output --rootfs-tar --top 0\n"
        ),
    )
    parser.add_argument(
        "output_dir",
        nargs="?",
        metavar="OUTPUT_DIR",
        type=Path,
        help=(
            "Buildroot output directory (contains target/, build/, images/). "
            "Auto-detected from the SDK tree when omitted."
        ),
    )
    parser.add_argument(
        "-o",
        "--output-dir",
        dest="output_opt",
        metavar="DIR",
        type=Path,
        help="Buildroot output directory (alternative to positional OUTPUT_DIR).",
    )
    parser.add_argument(
        "--file-list",
        metavar="PATH",
        type=Path,
        help=(
            "Use this package file list instead of "
            "OUTPUT_DIR/build/packages-file-list.txt."
        ),
    )
    parser.add_argument(
        "--rootfs-tar",
        nargs="?",
        const=AUTO_TAR,
        default=None,
        metavar="PATH",
        help=(
            "Profile a rootfs tar archive instead of OUTPUT_DIR/target. "
            "If PATH is omitted, use OUTPUT_DIR/images/rootfs.tar."
        ),
    )
    parser.add_argument(
        "--dir-depth",
        type=int,
        default=2,
        metavar="N",
        help="Directory grouping depth for the directory breakdown (default: 2).",
    )
    parser.add_argument(
        "--top",
        type=int,
        default=15,
        metavar="N",
        help="Show top N rows per section; 0 shows all rows (default: 15).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit the complete report as JSON instead of text.",
    )
    args = parser.parse_args(argv)
    if args.dir_depth < 1:
        parser.error("--dir-depth must be >= 1")
    if args.top < 0:
        parser.error("--top must be >= 0")
    return args


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(argv)
    output_dir = resolve_output_dir(args)
    owners, file_list_label = load_owners(output_dir, args.file_list)

    if args.rootfs_tar is not None:
        if args.rootfs_tar == AUTO_TAR:
            tar_path = output_dir / "images" / "rootfs.tar"
        else:
            tar_path = Path(args.rootfs_tar).expanduser().resolve()
        if not tar_path.is_file():
            raise SystemExit(f"error: rootfs tar archive not found: {tar_path}")
        files, counters = collect_from_tar(tar_path)
        report = build_report(
            source_kind="tar",
            source_path=tar_path,
            owners=owners,
            file_list_label=file_list_label,
            files=files,
            counters=counters,
            dir_depth=args.dir_depth,
        )
    else:
        target = output_dir / "target"
        if not target.is_dir():
            raise SystemExit(f"error: Buildroot target directory not found: {target}")
        files, counters = collect_from_target(target)
        report = build_report(
            source_kind="target",
            source_path=target,
            owners=owners,
            file_list_label=file_list_label,
            files=files,
            counters=counters,
            dir_depth=args.dir_depth,
        )

    if args.json:
        json.dump(report, sys.stdout, indent=2, ensure_ascii=False)
        sys.stdout.write("\n")
    else:
        print_text(report, args.top)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
