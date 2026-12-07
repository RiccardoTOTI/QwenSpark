"""Local coding benchmark task definitions for Qwen4-35B-A3B evaluation."""

from __future__ import annotations

from dataclasses import dataclass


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


if __name__ == "__main__":
    from benchmarks.run_pi_eval import main

    raise SystemExit(main())
