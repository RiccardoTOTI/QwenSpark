"""Reproducible local coding benchmark comparing RuleBased vs System-1 controllers."""

from __future__ import annotations

import argparse
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from inkling_agent.agent import AgentConfig, CodingAgent
from inkling_agent.config import LLMConfig
from inkling_agent.controller import (
    LlamaLogprobSystemOneBackend,
    OpenJevHttpBackend,
    SystemOneBackend,
    SystemOneDecisionController,
)
from inkling_agent.llm import LocalLLMClient
from inkling_agent.tools import WorkspaceGuard


@dataclass(frozen=True)
class BenchmarkTask:
    name: str
    prompt: str
    files: dict[str, str]
    max_iterations: int = 12


TASKS: list[BenchmarkTask] = [
    BenchmarkTask(
        name="bugfix_single_file",
        prompt="Fix the bug in calc.py so that all unit tests pass.",
        files={
            "calc.py": (
                "def add(a: int, b: int) -> int:\n"
                "    return a - b\n"
            ),
            "tests/test_calc.py": (
                "import unittest\n"
                "from calc import add\n\n"
                "class CalcTest(unittest.TestCase):\n"
                "    def test_add(self):\n"
                "        self.assertEqual(add(2, 3), 5)\n"
                "        self.assertEqual(add(-1, 4), 3)\n"
            ),
        },
        max_iterations=8,
    ),
    BenchmarkTask(
        name="multifile_feature_and_fix",
        prompt="Fix text_stats.py and formatter.py so all unit tests in tests/test_stats.py pass.",
        files={
            "text_stats.py": (
                '"""Text frequency helpers."""\n\n'
                "from collections import Counter\n\n\n"
                "def word_frequencies(text: str) -> dict[str, int]:\n"
                "    return dict(Counter(text.split()))\n"
            ),
            "formatter.py": (
                '"""Report formatting helpers."""\n\n'
                "from text_stats import top_words\n\n\n"
                "def format_report(text: str, n: int = 3) -> str:\n"
                "    pairs = top_words(text, n)\n"
                "    if not pairs:\n"
                '        return "No words."\n'
                '    return "\\n".join(f"{word}={count}" for word, count in pairs)\n'
            ),
            "tests/test_stats.py": (
                "import unittest\n"
                "from formatter import format_report\n"
                "from text_stats import top_words, word_frequencies\n\n\n"
                "class TextStatsTests(unittest.TestCase):\n"
                "    def test_word_frequencies_normalizes_case_and_punctuation(self):\n"
                '        freq = word_frequencies("Hello, hello! World? world.")\n'
                '        self.assertEqual(freq, {"hello": 2, "world": 2})\n\n'
                "    def test_top_words_orders_by_count_desc_then_word_asc(self):\n"
                '        result = top_words("banana apple banana cherry apple", 2)\n'
                '        self.assertEqual(result, [("apple", 2), ("banana", 2)])\n\n'
                "    def test_top_words_non_positive_n_returns_empty(self):\n"
                '        self.assertEqual(top_words("one two three", 0), [])\n'
                '        self.assertEqual(top_words("one two three", -2), [])\n\n'
                "    def test_format_report_uses_colon_space(self):\n"
                '        report = format_report("Cat dog cat!", 2)\n'
                '        self.assertEqual(report, "cat: 2\\ndog: 1")\n'
            ),
        },
        max_iterations=12,
    ),
    BenchmarkTask(
        name="stateful_lru_cache_edges",
        prompt="Fix all edge-case bugs in lru.py so every test in tests/test_lru.py passes.",
        files={
            "lru.py": (
                "class LRUCache:\n"
                "    def __init__(self, capacity: int) -> None:\n"
                "        self.capacity = capacity\n"
                "        self._data: dict[str, int] = {}\n\n"
                "    def get(self, key: str) -> int | None:\n"
                "        return self._data.get(key)\n\n"
                "    def put(self, key: str, value: int) -> None:\n"
                "        self._data[key] = value\n"
                "        if len(self._data) > self.capacity:\n"
                "            first_key = next(iter(self._data))\n"
                "            del self._data[first_key]\n"
            ),
            "tests/test_lru.py": (
                "import unittest\n"
                "from lru import LRUCache\n\n\n"
                "class LRUTests(unittest.TestCase):\n"
                "    def test_get_refreshes_recency(self):\n"
                "        c = LRUCache(2)\n"
                '        c.put("a", 1)\n'
                '        c.put("b", 2)\n'
                '        self.assertEqual(c.get("a"), 1)\n'
                '        c.put("c", 3)\n'
                '        self.assertIsNone(c.get("b"))\n'
                '        self.assertEqual(c.get("a"), 1)\n'
                '        self.assertEqual(c.get("c"), 3)\n\n'
                "    def test_update_existing_key_refreshes_recency(self):\n"
                "        c = LRUCache(2)\n"
                '        c.put("a", 1)\n'
                '        c.put("b", 2)\n'
                '        c.put("a", 10)\n'
                '        c.put("c", 3)\n'
                '        self.assertEqual(c.get("a"), 10)\n'
                '        self.assertIsNone(c.get("b"))\n\n'
                "    def test_zero_capacity_stores_nothing(self):\n"
                "        c = LRUCache(0)\n"
                '        c.put("a", 1)\n'
                '        self.assertIsNone(c.get("a"))\n'
            ),
        },
        max_iterations=12,
    ),
]


@dataclass(frozen=True)
class TaskRunRecord:
    task_name: str
    controller_mode: str
    success: bool
    verified: bool
    iterations: int
    sys2_tokens: int
    sys1_tokens: int
    sys1_calls: int
    sys1_fallbacks: int
    elapsed_seconds: float
    stop_reason: str


def run_task(
    task: BenchmarkTask,
    *,
    controller_mode: str,
    sys2_client: LocalLLMClient,
    sys1_backend: SystemOneBackend | None,
) -> TaskRunRecord:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for rel_path, content in task.files.items():
            file_path = root / rel_path
            file_path.parent.mkdir(parents=True, exist_ok=True)
            file_path.write_text(content, encoding="utf-8")

        guard = WorkspaceGuard(root)
        controller = None
        if controller_mode in {"openjev", "llama-logprob"} and sys1_backend is not None:
            controller = SystemOneDecisionController(
                backend=sys1_backend,
                require_tests_for_success=True,
            )

        agent = CodingAgent(
            llm=sys2_client,
            workspace=guard,
            controller=controller,
            config=AgentConfig(
                max_iterations=task.max_iterations,
                require_tests_for_success=True,
            ),
        )

        start = time.monotonic()
        result = agent.run(task.prompt)
        elapsed = time.monotonic() - start

        sys1_tokens = 0
        sys1_calls = 0
        sys1_fallbacks = 0
        if isinstance(controller, SystemOneDecisionController):
            sys1_tokens = controller.stats.total_tokens
            sys1_calls = controller.stats.calls
            sys1_fallbacks = controller.stats.fallbacks

        return TaskRunRecord(
            task_name=task.name,
            controller_mode=controller_mode,
            success=result.success,
            verified=result.verified,
            iterations=result.iterations,
            sys2_tokens=result.total_tokens,
            sys1_tokens=sys1_tokens,
            sys1_calls=sys1_calls,
            sys1_fallbacks=sys1_fallbacks,
            elapsed_seconds=elapsed,
            stop_reason=result.stop_reason,
        )


def print_summary(records: list[TaskRunRecord]) -> None:
    print("\n| Task | Controller | Verified | Iters | Sys2 Tokens | Sys1 Tokens | Time (s) |")
    print("|------|------------|----------|------:|------------:|------------:|---------:|")
    for r in records:
        status = "PASS" if (r.success and r.verified) else "FAIL"
        print(
            f"| {r.task_name} | {r.controller_mode} | {status} | {r.iterations} | "
            f"{r.sys2_tokens} | {r.sys1_tokens} | {r.elapsed_seconds:.1f} |"
        )


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run local coding benchmark on Inkling-2-Mini (rules vs system1)."
    )
    parser.add_argument(
        "--controller",
        choices=("rules", "openjev", "llama-logprob", "compare-openjev", "compare-logprob"),
        default="rules",
        help="Controller mode to benchmark (default: rules).",
    )
    parser.add_argument(
        "--tasks",
        nargs="*",
        default=None,
        help="Optional subset of task names to run.",
    )
    parser.add_argument(
        "--sys2-url",
        default="http://127.0.0.1:8080/v1",
        help="System-2 llama-server base URL.",
    )
    parser.add_argument(
        "--sys2-model",
        default="inkling-2-mini-pi",
        help="System-2 model alias.",
    )
    parser.add_argument(
        "--sys1-url",
        default=None,
        help="System-1 base URL (default: http://127.0.0.1:8009/v1 for openjev, http://127.0.0.1:8081/v1 for llama-logprob).",
    )
    parser.add_argument(
        "--sys1-model",
        default=None,
        help="System-1 model alias.",
    )
    args = parser.parse_args(argv)

    selected = [t for t in TASKS if not args.tasks or t.name in args.tasks]
    if not selected:
        print(f"No matching tasks. Available: {[t.name for t in TASKS]}", file=sys.stderr)
        return 2

    if args.controller == "compare-openjev":
        modes = ["rules", "openjev"]
    elif args.controller == "compare-logprob":
        modes = ["rules", "llama-logprob"]
    else:
        modes = [args.controller]

    sys2_client = LocalLLMClient(LLMConfig(base_url=args.sys2_url, model=args.sys2_model))

    def _make_backend(mode: str) -> SystemOneBackend | None:
        if mode == "openjev":
            return OpenJevHttpBackend(
                base_url=args.sys1_url or "http://127.0.0.1:8081/v1",
                model=args.sys1_model or "ggml-org/Kev-4B-GGUF",
            )
        if mode == "llama-logprob":
            return LlamaLogprobSystemOneBackend(
                LLMConfig(
                    base_url=args.sys1_url or "http://127.0.0.1:8081/v1",
                    model=args.sys1_model or "qwen2.5-1.5b-instruct",
                    timeout_seconds=10.0,
                    max_tokens=1,
                    temperature=0.0,
                )
            )
        return None

    records: list[TaskRunRecord] = []
    for mode in modes:
        backend = _make_backend(mode)
        for task in selected:
            print(f"Running [{mode}] {task.name}...", file=sys.stderr)
            rec = run_task(
                task,
                controller_mode=mode,
                sys2_client=sys2_client,
                sys1_backend=backend,
            )
            records.append(rec)
            print(
                f"  -> verified={rec.verified} iters={rec.iterations} "
                f"sys2_tok={rec.sys2_tokens} sys1_tok={rec.sys1_tokens} "
                f"fallbacks={rec.sys1_fallbacks} time={rec.elapsed_seconds:.1f}s"
                + ("" if rec.verified else f" reason={rec.stop_reason}"),
                file=sys.stderr,
            )

    print_summary(records)
    return 0 if all(r.success and r.verified for r in records) else 1


if __name__ == "__main__":
    raise SystemExit(main())
