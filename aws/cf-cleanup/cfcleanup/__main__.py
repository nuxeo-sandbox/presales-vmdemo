"""Command dispatcher for the cleanup tool.

Usage:
    python3 -m cfcleanup <command> [args]

Commands:
    setup      one-shot batch setup: gather + report + workbook
    gather     enumerate stacks across regions into a new batch
    report     write report.md for a batch
    workbook   write the <date>-cf-cleanup.xlsx review workbook
    delete     empty S3 + start a stack delete (no prompt, no monitoring)
    status     poll in-flight deletions
    run        one-shot human-driven delete: inspect -> confirm -> delete -> monitor
"""
from __future__ import annotations

import importlib
import os
import sys

from . import common

# Command -> module attribute. Modules are imported lazily so the single-stack
# path (`run`) never pulls in openpyxl, which only the workbook commands need.
COMMANDS = {
    "setup": "setup",
    "gather": "gather",
    "report": "report",
    "workbook": "workbook",
    "delete": "delete",
    "status": "status",
    "run": "run",
}


DESCRIPTIONS = {
    "setup": "gather + report + workbook for a new batch",
    "gather": "enumerate stacks across regions into a new batch",
    "report": "write report.md for a batch",
    "workbook": "write the review workbook for a batch",
    "delete": "empty S3 + start a stack delete (no prompt, no monitoring)",
    "status": "poll in-flight deletions",
    "run": "confirm, delete, then monitor until complete",
}


def usage() -> str:
    # The wrapper treats a bare stack id as `run`; the raw module does not.
    single = "<stack-id> [region]" if "CFCLEANUP_PROG" in os.environ else "run <stack-id> [region]"
    lines = [
        f"usage: {common.PROG} {single}",
        f"       {common.PROG} <command> [args]",
        "",
        "Delete one stack: confirm, delete, then monitor until complete.",
        "",
        "commands:",
    ]
    lines += [f"  {name:<9} {DESCRIPTIONS[name]}" for name in COMMANDS]
    lines += ["", f"Run '{common.PROG} <command> --help' for command options."]
    usage_text = "\n".join(lines)
    return usage_text


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] in ("-h", "--help"):
        print(usage())
        return 0 if argv else 2

    cmd, rest = argv[0], argv[1:]
    module_name = COMMANDS.get(cmd)
    if module_name is None:
        print(f"unknown command: {cmd}\n", file=sys.stderr)
        print(usage(), file=sys.stderr)
        return 2

    fn = importlib.import_module(f".{module_name}", __package__).main
    ret = fn(rest)
    return ret


if __name__ == "__main__":
    raise SystemExit(main())
