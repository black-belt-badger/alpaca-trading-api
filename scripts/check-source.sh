#!/usr/bin/env bash
set -euo pipefail

locked=(stack --stack-yaml stack-source-checks.yaml --system-ghc --no-install-ghc --lock-file=error-on-write)
case ${1:-} in
    "")
        # The online setup already registered the library in this snapshot.
        exec "${locked[@]}" exec -- runghc -package=archive-inventory -Wall -Werror scripts/Inventory.hs
        ;;
    --markdown)
        snapshot=$("${locked[@]}" path --snapshot-install-root)
        exec "$snapshot/bin/haddock-bundles" check-markdown "$PWD"
        ;;
    *)
        printf '%s\n' 'Usage: bash scripts/check-source.sh [--markdown]' >&2
        exit 2
        ;;
esac
