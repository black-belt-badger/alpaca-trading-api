#!/usr/bin/env bash
# Run from the extracted archive after cabal test, inside verify.sh.
set -euo pipefail
out=$1
db=$out/package.db
prefix=$out/installed
ghc-pkg init "$db"
cabal path --output-format=json > "$out/paths.json"
cp dist-newstyle/cache/plan.json "$out/archive-plan.json"

# Only register the library dependencies actually selected in this plan.
python3 - "$out" <<'PY'
import json
from pathlib import Path
import shutil
import sys

out = Path(sys.argv[1])
store = Path(json.loads((out / 'paths.json').read_text())['compiler']['store-path'])
plan = json.loads((out / 'archive-plan.json').read_text())['install-plan']
units = {p['id']: p for p in plan}
lib, = [p for p in plan if p['pkg-name'] == 'alpaca-trading-api' and p['component-name'] == 'lib']
if lib['style'] != 'local' or Path(lib['pkg-src']['path']).resolve() != Path.cwd():
    sys.exit('wrong library origin')
pending = list(lib['depends'])
seen = set()
while pending:
    key = pending.pop()
    unit = units[key]
    if key in seen or unit['type'] == 'pre-existing':
        continue
    seen.add(key)
    shutil.copy(store / 'package.db' / (key + '.conf'), out / 'package.db')
    pending.extend(unit['depends'])
PY
ghc-pkg --package-db="$db" recache
ghc-pkg --no-user-package-db --package-db="$db" check

# Build and install with Cabal Simple, independently of v2's inplace units.
printf 'import Distribution.Simple\nmain = defaultMain\n' > "$out/Setup.hs"
setup=(runghc -no-user-package-db "$out/Setup.hs")
configure=(configure --package-db=clear --package-db=global --package-db="$db"
           --prefix="$prefix" --ghc-options=-Werror)
"${setup[@]}" "${configure[@]}"
"${setup[@]}" build
"${setup[@]}" copy
"${setup[@]}" register
pkg=(ghc-pkg --no-user-package-db --package-db="$db")
unit=$("${pkg[@]}" field alpaca-trading-api id --simple-output)
"${pkg[@]}" describe alpaca-trading-api > "$out/unit.conf"
grep -Fq "$prefix/lib" "$out/unit.conf"
cp -R examples/offline-consumer "$out/caller"
cd "$out/caller"
"${setup[@]}" "${configure[@]}" --dependency="alpaca-trading-api=$unit"
"${setup[@]}" build
"${setup[@]}" copy
mkdir "$out/empty"
(cd "$out/empty" && "$prefix/bin/offline-consumer") | tee "$out/transcript"
sha256sum "$out/transcript"
bash "$out/probes.sh" "$db" "$unit"
