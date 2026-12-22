"""Keep native test output and recent XCTest crash reports after a hosted run."""

import argparse
import json
from pathlib import Path
import shutil


def collect(workspace: Path, output: Path, started: Path, home: Path):
    since = started.stat().st_mtime
    output.mkdir(parents=True, exist_ok=True)
    copied = []
    errors = []

    def copy(source, relative):
        destination = output / relative
        try:
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)
            copied.append(str(relative))
        except OSError as error:
            errors.append({"path": str(source), "error": str(error)})

    logs = workspace / "bazel-testlogs/submodules/AyuPluginBridge/AyuPluginBridgeCITests"
    if logs.is_dir():
        for source in logs.rglob("*"):
            if source.is_file() and source.stat().st_mtime >= since:
                copy(source, Path("bazel-testlogs") / source.relative_to(logs))

    # xctestrunner deletes its temporary simulator. Host crash reports survive it.
    reports = home / "Library/Logs/DiagnosticReports"
    if reports.is_dir():
        for source in reports.rglob("*"):
            if source.suffix not in (".ips", ".crash") or not source.is_file():
                continue
            if source.stat().st_mtime < since:
                continue
            text = source.read_text(encoding="utf-8", errors="replace")
            if not any(name in text.lower() for name in ("xctest", "ayupluginbridgecitests", "ayupluginbridgetesthost")):
                continue
            copy(source, Path("crashes") / source.relative_to(reports))

    summary = {"started_at": since, "copied": copied, "errors": errors}
    (output / "collection.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path.cwd())
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--started", type=Path, required=True)
    args = parser.parse_args()
    collect(args.workspace, args.output, args.started, Path.home())


if __name__ == "__main__":
    main()
