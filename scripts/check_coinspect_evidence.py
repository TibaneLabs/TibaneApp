#!/usr/bin/env python3
"""Check the blank Coinspect release worksheet offline, without running the app."""

from collections import defaultdict
from pathlib import Path
import re
import sys

DOCS = Path(__file__).resolve().parents[1] / "docs"
REVISION = "9b707066ffb37182683bd4e36f19cfd891694a54"

# Inventory from WSB/README.md at REVISION. Variant suffixes are part of the ID.
SHARED = {
    f"WSB-{family}-{number:03d}"
    for family, numbers in {
        "PERM": (1, 3, 4, 5, 6, 9),
        "VERI": range(1, 8),
        "THRE": range(1, 8),
        "PHYS": (1, 3, 4, 5),
    }.items()
    for number in numbers
}
BOTH = {"PERM-002", "PERM-010", "PHYS-002", "PHYS-006"}
MOBILE = {f"WSB-{code}~Mobile" for code in BOTH | {"PERM-007"}}
BROWSER = {f"WSB-{code}~Browser" for code in BOTH | {"PERM-008"}}


def rows(markdown):
    for line in markdown.splitlines():
        if line.startswith("| ") and line.endswith(" |"):
            yield [cell.strip() for cell in line[1:-1].split("|")]


def check(review, template):
    for name, text in (("control review", review), ("worksheet", template)):
        if f"/{REVISION}/WSB" not in text:
            yield f"Expected Coinspect revision {REVISION} in {name}"

    controls = set()
    related = defaultdict(set)
    for row in rows(review):
        if re.fullmatch(r"\d+\.\d+", row[0]):
            controls.add(row[0])
            if row[-1] != "—":
                for code in row[-1].split(", "):
                    related[f"WSB-{code}"].add(row[0])
    if set(related) != SHARED | MOBILE:
        yield f"Control review inventory differs by {sorted(set(related) ^ (SHARED | MOBILE))}"

    seen = set()
    headers = 0
    for row in rows(template):
        code = row[0]
        if code == "WSB variant":
            headers += 1
            if row[-2:] != ["Android", "iOS"]:
                yield "Expected separate Android and iOS columns"
        if not code.startswith("WSB-"):
            continue
        if code in seen:
            yield f"Duplicate {code}"
        seen.add(code)
        if len(row) != 6 or not all(row):
            yield f"{code} needs six populated fields"
            continue
        cited = set(row[1].split(", "))
        if not cited <= controls:
            yield f"{code} cites unknown controls {sorted(cited - controls)}"
        if code in BROWSER:
            status = "Not applicable"
        else:
            status = "Pending"
            if cited != related.get(code):
                yield f"{code} disagrees with the control review"
            if "](" not in row[3]:
                yield f"{code} needs a reference"
        if row[4:] != [status, status]:
            yield f"{code} needs {status!r} on both platforms in the template"

    if headers != 5:
        yield "Expected a table for each family and one for browser-only variants"
    for missing in sorted((SHARED | MOBILE | BROWSER) - seen):
        yield f"Missing {missing}"
    for extra in sorted(seen - (SHARED | MOBILE | BROWSER)):
        yield f"Unexpected {extra}"
    for link in re.findall(r"\]\(([^)]+)\)", template):
        if not link.startswith("https://") and not (DOCS / link.split("#")[0]).is_file():
            yield f"Missing local reference {link}"


if __name__ == "__main__":
    review = (DOCS / "wallet-security-framework.md").read_text(encoding="utf-8")
    template = (DOCS / "coinspect-mobile-evidence.md").read_text(encoding="utf-8")
    errors = list(check(review, template))
    if errors:
        sys.exit("\n".join(errors))
    print(f"Worksheet checked • {len(SHARED)} shared, {len(MOBILE)} mobile, "
          f"{len(BROWSER)} browser-only • signed device results pending")
