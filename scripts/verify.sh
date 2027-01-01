#!/usr/bin/env bash
# Run from a clean source tree. No downloads or inherited package environment.
set -euo pipefail
if [[ $# == 0 ]]; then
    exec unshare -Urn env -i HOME="$HOME" PATH="$PATH" LANG=C.UTF-8 \
        STACK_ROOT="${STACK_ROOT:-$HOME/.stack}" CABAL_DIR="${CABAL_DIR:-$HOME/.cabal}" \
        TMPDIR="${TMPDIR:-/tmp}" GHC_ENVIRONMENT=- bash "$0" isolated
fi

[[ $1 == isolated ]]
[[ $(awk -F: 'NR>2 {gsub(/ /,"",$1); print $1}' /proc/net/dev) == lo ]]
awk 'NR>1 && $1!="lo" {exit 1}' /proc/net/route
awk '$NF!="lo" {exit 1}' /proc/net/ipv6_route
echo "Only loopback present, no external routes"
root=$(pwd -P)
tmp=$(realpath -e "$TMPDIR")
[[ $tmp != "$root" && $tmp != "$root/"* ]]
out=$(mktemp -d "$tmp/trading.XXXXXXXX")
export TMPDIR="$out/tmp"
mkdir "$TMPDIR"
echo "Evidence in $out"
pkg=alpaca-trading-api-0.1.0.0
stack_version=$(stack --version)
[[ $stack_version == "Version 3.11.1,"*"hpack-0.39.6"* ]]
[[ $(ghc --numeric-version) == 9.10.3 ]]
[[ $(hpack --version) == 'hpack version 0.39.6' ]]
[[ $(cabal --numeric-version) == 3.16.1.0 ]]
echo "$stack_version"
realpath "$(command -v ghc)" "$STACK_ROOT"
sha256sum stack.yaml.lock "$CABAL_DIR/packages/hackage.haskell.org/01-index.tar.gz"
locked=(stack --system-ghc --no-install-ghc --lock-file=error-on-write)
"${locked[@]}" path --compiler-exe

metadata() (
    cd "$1"
    cp "$2.cabal" "$out/$2.expected"
    hpack --force
    cmp "$out/$2.expected" "$2.cabal"
    cabal check
)

verify_package() {
    bash scripts/check-source.sh
    if [[ ${1:-} == --markdown ]]; then
        bash scripts/check-source.sh --markdown
    fi
    metadata . alpaca-trading-api
    metadata examples/offline-consumer offline-consumer
    "${locked[@]}" test --ghc-options=-Werror
    cabal build --offline --enable-tests --ghc-options=-Werror
    cabal test --offline --enable-tests --ghc-options=-Werror --test-show-details=direct
    bash scripts/check-source.sh
}

# Original Hackage alpaca-trading-api-0.1.0.0.tar.gz, SHA-256
# f6054a1aacb9462ffc9592e3572ef75ae5f41638ddaa69f787c36f5126f8de8e
sha256sum -c <<'RELEASED_CALLER'
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
RELEASED_CALLER
verify_package
cp dist-newstyle/cache/plan.json "$out/source-plan.json"
cabal sdist --output-directory="$out"
cd "$out"
sha256sum "$pkg.tar.gz" > source.sha256
sha256sum -c source.sha256
tar tzf "$pkg.tar.gz" > source.members
tar xzf "$pkg.tar.gz"
cd "$pkg"
cmp FIXTURES.md "$root/FIXTURES.md"
verify_package --markdown
docs_stack=("${locked[@]}" --stack-yaml stack-source-checks.yaml)
docs_tools=$("${docs_stack[@]}" path --snapshot-install-root)
docs_checker="$docs_tools/bin/haddock-bundles"
docs=("${docs_stack[@]}" exec -- runghc -package=aeson -package=xml-conduit -package=temporary -Wall -Werror scripts/Documentation.hs)
"${docs[@]}" --coverage-policy > "$out/haddock-coverage.json"
read -r revision _ < "$out/source.sha256"
"$docs_checker" --policy "$out/haddock-coverage.json" check-coverage \
    alpaca-trading-api.cabal lib "$revision" "$(uname -m)-linux" "ghc-$(ghc --numeric-version)" \
    --flag synthetic-lifecycle=false
cp scripts/probes.sh "$out"
bash scripts/install.sh "$out" "${pkg#alpaca-trading-api-}"
# Stack already requests Hoogle for the package. Forwarding --hoogle also breaks index generation.
"${locked[@]}" haddock --no-haddock-deps
cabal haddock --offline --haddock-for-hackage
cp "dist-newstyle/$pkg-docs.tar.gz" "$out"
tar xzf "$out/$pkg-docs.tar.gz" -C "$out"
tar tzf "$out/$pkg-docs.tar.gz" > "$out/docs.members"
"${docs[@]}" "$docs_checker" "$out" \
    "$out/$pkg-docs" .stack-work/dist/*/*/doc/html/alpaca-trading-api
cd "$out"
sha256sum -c source.sha256
sha256sum "$pkg-docs.tar.gz" > docs.sha256
cat source.sha256 docs.sha256
echo "PASS archive replay"
