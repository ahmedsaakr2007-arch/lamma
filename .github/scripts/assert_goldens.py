#!/usr/bin/env python3
"""Fail unless all four help goldens actually ran and matched.

`flutter test --reporter json` reports a skipped test as a success, so a run
where the goldens were skipped (a skip left in, a non-Linux runner, a renamed
test) still exits 0 and looks green. This reads the report and requires four
golden tests, unskipped, not hidden, passing, covering both languages at both
lengths, and the run as a whole to have succeeded.

Usage: assert_goldens.py <report.json>
"""

import json
import sys

EXPECTED_COUNT = 4


def read_events(path):
    """Reporter events, ignoring any non-JSON lines the tool prints first."""
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue
            if isinstance(event, dict) and "type" in event:
                yield event


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: assert_goldens.py <report.json>")

    names, results, done = {}, {}, None
    for event in read_events(sys.argv[1]):
        kind = event.get("type")
        if kind == "testStart":
            names[event["test"]["id"]] = event["test"]["name"]
        elif kind == "testDone":
            results[event["testID"]] = event
        elif kind == "done":
            done = event

    problems = []

    if done is None:
        problems.append("the run never finished: no done event in the report")
    elif not done.get("success"):
        problems.append("the test run reported failure")

    goldens = sorted(
        ((tid, name) for tid, name in names.items() if name.startswith("golden:")),
        key=lambda pair: pair[0],
    )

    if len(goldens) != EXPECTED_COUNT:
        problems.append(
            f"expected {EXPECTED_COUNT} golden tests, found {len(goldens)}: "
            f"{[name for _, name in goldens]}"
        )

    for tid, name in goldens:
        result = results.get(tid, {})
        if result.get("skipped"):
            problems.append(f"skipped, so it compared no pixels: {name}")
        elif result.get("hidden"):
            problems.append(f"hidden, so it did not run as a test: {name}")
        elif result.get("result") != "success":
            problems.append(f"{result.get('result', 'no result')}: {name}")

    for language in ("Arabic", "English"):
        found = sum(1 for _, name in goldens if language in name)
        if found != 2:
            problems.append(f"expected two {language} goldens, found {found}")
    full_length = sum(1 for _, name in goldens if "full length" in name)
    if full_length != 2:
        problems.append(f"expected two full-length goldens, found {full_length}")

    if problems:
        print("goldens: the four help goldens did not run as expected", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        sys.exit(1)

    print(f"goldens: {EXPECTED_COUNT} of {EXPECTED_COUNT} ran and matched their committed images")
    for _, name in goldens:
        print(f"  ok  {name}")


main()
