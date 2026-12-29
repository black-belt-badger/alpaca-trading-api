#!/usr/bin/env bash
# Compile in the external caller, with the same registered unit every time.
set -euo pipefail
db=$1
unit=$2
compiler=(ghc -i -no-user-package-db -package-db "$db" -hide-all-packages
          -package base -package aeson -package text -package bytestring -package time
          -package-id "$unit" -fforce-recomp -fno-code)
cat > Base.inc <<'EOF'
{-# LANGUAGE OverloadedStrings, PatternSynonyms #-}
module Probe where
import Alpaca.Trading.Account
import Alpaca.Trading.Read
import Data.Aeson (decodeStrict')
import Data.Coerce
import Data.Data
import GHC.Generics (from)
newtype Custom = Custom Account
good :: TradingRead Account
good = account
EOF
cp Base.inc Probe.hs
"${compiler[@]}" Probe.hs
reject() {
    local label=$1 expected=$2
    cat Base.inc > Probe.hs
    printf '%s\n' "$3" >> Probe.hs
    if "${compiler[@]}" Probe.hs > "$label.log" 2>&1; then
        echo "Unexpected compile success for $label" >&2
        exit 1
    fi
    tr "\n" " " < "$label.log" | grep -Ei "$expected" > /dev/null || { cat "$label.log"; exit 1; }
    echo "PASS rejected $label"
}
reject constructor 'Data constructor not in scope.*Get|Not in scope.*Get' \
    $'bad :: TradingRead Custom\nbad = Get "/v2/other" [] (const (fail "unused"))'
reject binding "Couldn't match|Couldn’t match" $'bad :: TradingRead Custom\nbad = account'
reject role "Couldn't match|Couldn’t match" $'bad :: TradingRead Custom\nbad = coerce account'
for field in method target path query; do
    reject "$field" 'record selector|record field|No constructor has all these fields' \
        "bad = account { $field = undefined }"
done
reject pattern 'Not in scope.*Get' 'pattern Fake p q d = Get p q d'
reject generic 'No instance for.*Generic' 'bad = from account'
reject data 'No instance for.*Data' 'bad = toConstr account'
reject deserialize 'No instance for.*Read' 'bad = read "fake" :: TradingRead Account'
reject json 'No instance for.*FromJSON' "bad = decodeStrict' \"{}\" :: Maybe (TradingRead Account)"
reject map 'No instance for.*Functor' 'bad = fmap Custom account'
reject sender 'not in scope.*send' 'bad = send account'
reject origin 'not in scope.*origin' 'bad = origin account'
reject mutation 'not in scope.*submit' 'bad = submit account'

# Import errors must identify the specific boundary being tested.
for name in Internal Wire TestTransport; do
    printf 'module Probe where\nimport Alpaca.Trading.%s\n' "$name" > Probe.hs
    if "${compiler[@]}" Probe.hs > "$name.log" 2>&1; then exit 1; fi
    reason="hidden module"
    if [[ $name == TestTransport ]]; then reason="Could not find module"; fi
    grep -qi "$reason" "$name.log" || { cat "$name.log"; exit 1; }
    echo "PASS rejected import of $name"
done
