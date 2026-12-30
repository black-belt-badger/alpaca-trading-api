#!/usr/bin/env bash
# Run from the extracted archive after cabal test, inside verify.sh.
set -euo pipefail
out=$1
version=$2
db=$out/package.db
prefix=$out/installed
ghc-pkg init "$db"
cabal path --output-format=json > "$out/paths.json"
cp dist-newstyle/cache/plan.json "$out/archive-plan.json"

stack --stack-yaml stack-source-checks.yaml --system-ghc --no-install-ghc --lock-file=error-on-write \
    exec -- runghc -package=aeson -package=cabal-origin -package=Cabal-syntax -Wall -Werror \
    scripts/InstallPlan.hs "$out" "$version"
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
