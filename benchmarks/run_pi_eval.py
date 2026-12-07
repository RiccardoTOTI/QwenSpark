"""Evaluate local LLMs through the `pi` harness (--mode json) with independent unittest verification."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from benchmarks.run_benchmark import TASKS, BenchmarkTask


def _verify_workspace(root: Path) -> tuple[bool, str]:
    """Run independent unittest discovery in the temporary task workspace."""
    proc = subprocess.run(
        [sys.executable, "-m", "unittest", "discover", "-s", "tests", "-v"],
        cwd=str(root),
        capture_output=True,
        text=True,
        timeout=30.0,
        check=False,
    )
    output = (proc.stderr or proc.stdout or "").strip()
    last_line = output.splitlines()[-1] if output else f"exit={proc.returncode}"
    return proc.returncode == 0, last_line


def _build_long_context_task() -> BenchmarkTask:
    """20-module Python workspace (~18K chars) with a subtle bug in module_17.py."""
    files: dict[str, str] = {}
    for idx in range(1, 21):
        mod_name = f"pkg/module_{idx:02d}.py"
        if idx == 17:
            # Subtle bug: off-by-one threshold (> instead of >=) and wrong discount multiplier.
            body = (
                f'"""Pricing rules for tier {idx}."""\n\n'
                "def compute_tier_17_total(items: list[tuple[str, float, int]]) -> float:\n"
                '    """Return total cost; apply 10% discount when subtotal >= 100.0."""\n'
                "    subtotal = sum(price * qty for _name, price, qty in items)\n"
                "    if subtotal > 100.0:\n"
                "        return round(subtotal * 0.85, 2)\n"
                "    return round(subtotal, 2)\n"
            )
        else:
            body = (
                f'"""Helper module {idx:02d} for order pipeline."""\n\n'
                f"TIER_ID = {idx}\n\n"
                f"def normalize_code_{idx:02d}(code: str) -> str:\n"
                f'    """Normalize an order code for stage {idx:02d}."""\n'
                "    cleaned = code.strip().upper()\n"
                f'    return f"S{idx:02d}-{{cleaned}}"\n\n'
                f"def compute_fee_{idx:02d}(amount: float, rate: float = 0.0{idx % 9 + 1}) -> float:\n"
                f'    """Compute stage {idx:02d} handling fee."""\n'
                "    if amount <= 0:\n"
                "        return 0.0\n"
                "    return round(amount * rate, 2)\n"
            )
        files[mod_name] = body

    files["pkg/__init__.py"] = ""
    files["tests/test_pipeline.py"] = (
        "import unittest\n"
        "from pkg.module_17 import compute_tier_17_total\n\n\n"
        "class PipelineTests(unittest.TestCase):\n"
        "    def test_exact_threshold_gets_ten_percent_discount(self):\n"
        '        self.assertEqual(compute_tier_17_total([("widget", 50.0, 2)]), 90.0)\n\n'
        "    def test_above_threshold_gets_ten_percent_discount(self):\n"
        '        self.assertEqual(compute_tier_17_total([("widget", 40.0, 3)]), 108.0)\n\n'
        "    def test_below_threshold_no_discount(self):\n"
        '        self.assertEqual(compute_tier_17_total([("widget", 25.0, 2)]), 50.0)\n'
    )

    return BenchmarkTask(
        name="long_context_20_modules",
        prompt=(
            "This project has 20 modules under pkg/. Run the test suite, locate the failing "
            "pricing logic, fix it cleanly without breaking any other files, and verify all tests pass."
        ),
        files=files,
        max_iterations=12,
    )


PI_EVAL_TASKS: list[BenchmarkTask] = [*TASKS, _build_long_context_task()]


@dataclass(frozen=True)
class PiEvalRecord:
    task_name: str
    verified: bool
    tests_summary: str
    tool_calls: int
    failed_tool_calls: int
    total_tokens: int
    elapsed_seconds: float
    error: str | None = None


def _parse_pi_json_stream(stdout: str) -> tuple[int, int, int, str | None]:
    tool_calls = 0
    failed_tool_calls = 0
    total_tokens = 0
    last_error: str | None = None

    for line in stdout.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue

        ev_type = event.get("type")
        if ev_type == "tool_execution_start":
            tool_calls += 1
        elif ev_type == "tool_execution_end":
            if event.get("isError"):
                failed_tool_calls += 1
        elif ev_type == "message_end":
            msg = event.get("message")
            if isinstance(msg, dict):
                usage = msg.get("usage")
                if isinstance(usage, dict):
                    tot = usage.get("totalTokens")
                    if isinstance(tot, int):
                        total_tokens += tot
                if msg.get("stopReason") == "error" and msg.get("errorMessage"):
                    last_error = str(msg["errorMessage"])

    return tool_calls, failed_tool_calls, total_tokens, last_error


def run_pi_task(
    task: BenchmarkTask,
    *,
    model: str,
    thinking: str | None,
    timeout: float,
) -> PiEvalRecord:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for rel_path, content in task.files.items():
            file_path = root / rel_path
            file_path.parent.mkdir(parents=True, exist_ok=True)
            file_path.write_text(content, encoding="utf-8")

        cmd = [
            "pi",
            "--no-extensions",
            "--no-mcp",
            "--no-skills",
            "--mode",
            "json",
            "--model",
            model,
        ]
        if thinking:
            cmd.extend(["--thinking", thinking])
        cmd.extend(["-p", task.prompt])

        start = time.monotonic()
        try:
            proc = subprocess.run(
                cmd,
                cwd=str(root),
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
            elapsed = time.monotonic() - start
            tool_calls, failed_tools, tokens, pi_err = _parse_pi_json_stream(proc.stdout)
        except subprocess.TimeoutExpired:
            elapsed = time.monotonic() - start
            return PiEvalRecord(
                task_name=task.name,
                verified=False,
                tests_summary="pi timed out",
                tool_calls=0,
                failed_tool_calls=0,
                total_tokens=0,
                elapsed_seconds=elapsed,
                error=f"Timed out after {timeout:.0f}s",
            )

        passed, summary = _verify_workspace(root)

        return PiEvalRecord(
            task_name=task.name,
            verified=passed,
            tests_summary=summary,
            tool_calls=tool_calls,
            failed_tool_calls=failed_tools,
            total_tokens=tokens,
            elapsed_seconds=elapsed,
            error=pi_err,
        )


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Benchmark local llama.cpp models through the `pi` harness."
    )
    parser.add_argument(
        "--model",
        default="llama-cpp/qwen4-35b-a3b",
        help="Model selector passed to `pi --model` (e.g. llama-cpp/qwen4-35b-a3b or llama-cpp/inkling-2-mini-pi).",
    )
    parser.add_argument(
        "--thinking",
        default="high",
        help="Thinking / reasoning effort passed to `pi --thinking` (default: high; Qwen4 supports low, high, xhigh).",
    )
    parser.add_argument(
        "--tasks",
        nargs="*",
        default=None,
        help="Optional subset of task names to run.",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=180.0,
        help="Per-task timeout in seconds (default: 180).",
    )
    args = parser.parse_args(argv)

    selected = [t for t in PI_EVAL_TASKS if not args.tasks or t.name in args.tasks]
    if not selected:
        print(f"No matching tasks. Available: {[t.name for t in PI_EVAL_TASKS]}", file=sys.stderr)
        return 2

    records: list[PiEvalRecord] = []
    for task in selected:
        print(f"Running [pi] {task.name}...", file=sys.stderr)
        rec = run_pi_task(task, model=args.model, thinking=args.thinking, timeout=args.timeout)
        records.append(rec)
        err_note = f" error={rec.error}" if rec.error else ""
        print(
            f"  -> verified={rec.verified} tool_calls={rec.tool_calls} "
            f"failed_tools={rec.failed_tool_calls} tokens={rec.total_tokens} "
            f"time={rec.elapsed_seconds:.1f}s ({rec.tests_summary}){err_note}",
            file=sys.stderr,
        )

    print("\n| Task | Harness | Verified | Tool Calls | Failed Tools | Total Tokens | Time (s) |")
    print("|------|---------|----------|-----------:|-------------:|-------------:|---------:|")
    for r in records:
        status = "PASS" if r.verified else "FAIL"
        print(
            f"| {r.task_name} | pi | {status} | {r.tool_calls} | "
            f"{r.failed_tool_calls} | {r.total_tokens} | {r.elapsed_seconds:.1f} |"
        )

    passed = sum(1 for r in records if r.verified)
    print(f"\nScore: {passed}/{len(records)} PASS")
    return 0 if passed == len(records) else 1


if __name__ == "__main__":
    raise SystemExit(main())
