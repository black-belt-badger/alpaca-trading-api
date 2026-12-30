#!/usr/bin/env bash
# Run from the repository root with the trusted comparison commit and fresh archives.
set -euo pipefail
if [[ $# != 3 ]]; then
    echo "Usage: $0 BASE_COMMIT CABAL_SDIST STACK_SDIST" >&2
    exit 2
fi
base=$1
locked=(stack --stack-yaml stack-source-checks.yaml --system-ghc --no-install-ghc --lock-file=error-on-write)
snapshot=$("${locked[@]}" path --snapshot-install-root)
guard="$snapshot/bin/python-guard"
if [[ ! -x "$guard" ]]; then
    "${locked[@]}" build --no-copy-bins python-guard
fi
mode=(check . "$base")
# This exact predecessor has no policy. Bind its first baseline to the reviewed index blob.
if [[ "$base" == 51fd34051614611c58e32f5ca06d9c21ae640259 ]]; then
    git --no-replace-objects cat-file -e "$base^{commit}"
    [[ $(git --no-replace-objects rev-parse --verify :.python-guard.jsonl) == 98630340a9977cbe14087ffae0882685c7f7ec1a ]] || {
        echo "Unexpected initial Python guard baseline" >&2
        exit 1
    }
    mode=(validate .)
fi
exec "$guard" "${mode[@]}" --archive cabal "$2" --archive stack "$3"
