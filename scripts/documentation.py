"""Check public Hoogle signatures against HTML and the installed library."""
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

out, stack_docs = map(Path, sys.argv[1:])
docs = out / "alpaca-trading-api-0.1.0.0-docs"
modules = "Account Assets Clock Decimal Orders Positions Read TradeUpdates".split()
imports = """module Signatures where
import Prelude hiding (until)
import Data.Text (Text)
import Data.ByteString (ByteString)
import Data.Time (UTCTime)
import Data.Word (Word64)
""" + "".join(f"import Alpaca.Trading.{name}\n" for name in modules)


def check_docs(root):
    hoogle = (root / "alpaca-trading-api.txt").read_text()
    if sorted(re.findall(r"^module Alpaca.Trading.(\w+)$", hoogle, re.M)) != modules:
        sys.exit("wrong Hoogle modules")
    signatures = re.findall(r"^\[?(\w+)\]? :: (.*)$", hoogle, re.M)
    if len(signatures) != 188:
        sys.exit(f"unexpected Hoogle count {len(signatures)}")
    expected = dict(signatures)
    found = set()
    for module in modules:
        page = root / f"Alpaca-Trading-{module}.html"
        source = page.read_text().replace("&nbsp;", " ")
        doc = ET.fromstring(source.replace(' xmlns="http://www.w3.org/1999/xhtml"', ''))
        for a in doc.findall(".//a[@class='def']"):
            key = a.get("id", "")
            if key.startswith("v:"):
                found.add(key[2:])
        for tag in doc.findall(".//*[@class='src']"):
            anchor = tag.find("a[@class='def']")
            if anchor is None or not anchor.get("id", "").startswith("v:"):
                continue
            text = "".join(tag.itertext()).split(" Source")[0]
            if " :: " in text:
                name, sig = text.split(" :: ", 1)
                rendered = expected.get(name, "")
                if tag.tag == "dfn":
                    rendered = rendered.partition(" -> ")[2]
                if rendered != sig:
                    sys.exit(f"HTML signature mismatch for {text}")
        for element in doc.iter():
            link = element.get("href") or element.get("src") or ""
            if link.startswith(("/", "http:", "https:", "../", "#")) or not link:
                continue
            file, _, fragment = link.partition("#")
            target = root / file
            if not target.is_file():
                sys.exit(f"missing Haddock file {file}")
            if file.startswith("Alpaca-Trading-") and fragment:
                if f'id="{fragment}"' not in target.read_text():
                    sys.exit(f"missing public anchor {link}")
    if set(expected) != found:
        sys.exit(f"HTML export drift {set(expected) ^ found}")
    checks = "".join(f"check{i} :: {sig}\ncheck{i} = {name}\n"
                     for i, (name, sig) in enumerate(signatures))
    (out / "Signatures.hs").write_text(imports + checks)
    subprocess.run(["ghc", "-i", "-no-user-package-db", "-package-db", str(out / "package.db"),
                    "-package", "alpaca-trading-api", "-fforce-recomp", "-fno-code",
                    "Signatures.hs"], cwd=out, check=True)
    print(f"PASS {len(signatures)} signatures and public anchors in {root}")


for directory in (docs, stack_docs):
    check_docs(directory)
    for name in ("README.md", "GUIDE.md", "CHANGELOG.md", "FIXTURES.md"):
        if (directory / name).read_bytes() != Path(name).read_bytes():
            sys.exit(f"documentation mismatch for {name}")

example, = re.findall(r"^```haskell\n(.*?)^```$", (docs / "GUIDE.md").read_text(), re.M | re.S)
(out / "Example.hs").write_text(example)
subprocess.run(["ghc", "-i", "-no-user-package-db", "-package-db", str(out / "package.db"),
                "-package", "alpaca-trading-api", "-Werror", "-Wall", "Example.hs", "-o", "example"],
               cwd=out, check=True)
if subprocess.check_output([out / "example"], cwd=out / "empty") != b"empty\n":
    sys.exit("guide example mismatch")
print("PASS packaged guide example")
