"""Check the shipped source inventory and authored local Markdown links."""
from collections import Counter
import hashlib
from pathlib import Path
import re
import sys

ledger = Path("FIXTURES.md")
rows = re.findall(r"^([0-9a-f]{64})  (.+)$", ledger.read_text(), re.M)
expected = Counter(path for _, path in rows)
ignored = {".git", ".stack-work", "dist-newstyle", "dist", ".gitignore", ledger.name}
actual = Counter()
for top in Path(".").iterdir():
    if top.name in ignored:
        continue
    paths = top.rglob("*") if top.is_dir() else [top]
    for path in paths:
        if path.is_file() and not (str(path) == ".github/workflows/ci.yml" and Path(".git").exists()):
            actual[str(path)] += 1
if actual != expected:
    sys.exit(f"missing or repeated {list(expected - actual)}, unlisted {list(actual - expected)}")
for digest, path in rows:
    if hashlib.sha256(Path(path).read_bytes()).hexdigest() != digest:
        sys.exit(f"source digest mismatch: {path}")
for page in Path(".").glob("*.md"):
    for link in re.findall(r"\]\(([^)]+)\)", page.read_text()):
        if not link.startswith("https://") and not (page.parent / link).is_file():
            sys.exit(f"missing link from {page}: {link}")
print(f"PASS {len(rows)} source hashes and local guide links")
