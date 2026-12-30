# Using the nine reads

[Overview](README.md) · [Synthetic provenance](FIXTURES.md) · [Changes](CHANGELOG.md)

## From a request to a result

Add `alpaca-trading-api >= 0.1.0.0 && < 0.2` to a Cabal component using
GHC 9.10.3. The complete independent example is in the source archive at
`examples/offline-consumer/app/Main.hs`. It needs only base, bytestring and
text alongside this library. This smaller example accepts an empty list.

```haskell
{-# LANGUAGE OverloadedStrings #-}
module Main where

import Alpaca.Trading.Positions (positions)
import Alpaca.Trading.Read (Outcome(..), decodeResponse, target)

main :: IO ()
main = case decodeResponse positions 200 [] "[]" of
  Success _ [] | target positions == "/v2/positions" -> putStrLn "empty"
  _ -> fail "unexpected projection"
```

The module names below follow `Alpaca.Trading.`. Each row produces
`TradingRead result` directly or in `Either Validation`. Handle `Left` before
attempting dispatch. Use a qualified Orders import to avoid Prelude's `until`.

| Module and builder | GET path | Result |
|---|---|---|
| Account.account | `/v2/account` | Account |
| Clock.clock | `/v2/clock` | Clock |
| Assets.assets | `/v2/assets` | [Asset] |
| Assets.asset | `/v2/assets/{symbol_or_asset_id}` | Asset |
| Positions.positions | `/v2/positions` | [Position] |
| Positions.position | `/v2/positions/{symbol_or_asset_id}` | Position |
| Orders.orders | `/v2/orders` | [Order] |
| Orders.order | `/v2/orders/{order_id}` | Order |
| Orders.orderByClientId | `/v2/orders:by_client_order_id` | Order |

`Read.method` returns GET. `Read.path` and `Read.query` are encoded parts.
`Read.target` includes any query. Never re-encode or log these values.
There is no body. Filters are editable drafts, while the result of a builder
has no record fields, public constructor, reader or response coercion.
Account, US clock and the positions list take no parameters.

## Serialization

The reference is [Trading OpenAPI](https://docs.alpaca.markets/openapi/trading-api.json)
3.1.2, info.version 2.0.1, frozen 2026-12-29 with SHA-256
`2df1fa22b39699a51b8d4b8b32603a19d26ca28618a152c5cdb966eb57f77140`.
The following local choices resolve incomplete schemas and examples.
The moving public URL is informational. Verification needs no download.

* The asset and position parameters are strings without a stated maximum.
  Supply one nonempty ASCII component or two separated by a single slash.
  Letters, digits, dot, underscore and hyphen are accepted, except whole
  dot or double-dot components. No escaped input, whitespace, backslash
  or URL punctuation. A pair stays one segment with `%2F`. Asset lookup
  can also carry a US equity CUSIP. Position aliases and pairs are unverified.
  Order IDs require exactly 36 ASCII characters, hex groups 8-4-4-4-12.
  `order` accepts an optional nested Bool. The literal colon lookup takes
  only `client_order_id`, nonblank and control-free, 1–128 Unicode characters.
  This applies the response maximum locally to the unconstrained query.
* Values preserve significant whitespace. Encode UTF-8 once with uppercase
  percent escapes outside ASCII alphanumerics and `-._~`. A literal percent
  becomes `%25`, space `%20` and plus `%2B`. CSV uses separately encoded
  members joined by literal commas. Reject blank members, controls and
  embedded commas. Empty lists and absent fields emit nothing. Booleans
  are lowercase. The following lists give exact single-key order.
* Start with `noAssetFilters`. Choose `status` active or inactive (default
  both), `asset_class` one class (default us_equity), `exchange` CSV and
  `attributes` any-match CSV. Exchanges require us_equity or us_index and
  may be AMEX, ARCA, BATS, NYSE, NASDAQ, NYSEARCA, OTC, TXSE or INDEX.
  INDEX requires explicit us_index. AssetAttribute choices are
  ptp_no_exception, ptp_with_exception, ipo, has_options, options_late_close,
  fractional_eh_enabled, overnight_tradable and overnight_halted.
* Start with `noOrderFilters`. Choose `status` open (default), closed or all,
  `limit` 1–500 (default 50), exclusive `after` then `until` submission times,
  `direction` asc or desc (default), `nested`, `symbols` CSV (compact crypto
  pairs without slashes, underlying symbols for options), `side` buy or sell,
  `asset_class` CSV, `before_order_id` and `after_order_id`. The latter two
  are exclusive nonblank control-free opaque cursors. Use at most one, with
  neither time bound. UTC bounds use Z or +00:00 and serialize with Z,
  discarding only insignificant trailing fractional zeros. After must be
  strictly earlier than until. A full page never triggers another read.
* The eleven AssetClass spellings are us_equity, us_option, crypto,
  crypto_perp, treasury, event_contract, corporate, global_equity, us_index,
  us_equity_chain and ipo. Only the order filter accepts all, alone.
  The orders array lacks explicit explode behavior. The audited choice follows
  getAllOrders prose with one CSV key. Multi-value interoperability is unverified.

## Reading responses

Pass a read, final numeric status, original header pairs and strict bytes to
`decodeResponse`. Only a final JSON 200 of the correct shape succeeds.
A single invalid member invalidates an entire array. There is no HTTP parser.
Unknown keys are ignored. Modeled keys enforce wire type and nullability.
A simple optional uses Maybe for omission. A required nullable amount uses
Maybe for null. A field allowing both uses `Missing`, `ExplicitNull` or
`Present`. Inbound enums preserve exact `Known` or `Unknown` text. Empty
enum strings are rejected outside the exceptions below. Revalidate any
reported identifier or enum before using it as input.

* Account requires UUID id and status. Only account_number accepts null.
  Optional currency, cash, buying power, legacy portfolio value, equity
  and block flags carry no entitlement. Prefer equity over portfolio_value.
* legacy_clock requires timestamp, next_open, next_close and is_open.
  Date-times use RFC 3339 with explicit zone, calendar validation, T and Z
  case-insensitive, offsets through ±23:59 and at most 12 fractional digits.
  UTC conversion is exact. Reject leap-second spellings and finer precision.
* Assets requires UUID id, class, exchange, symbol, nonempty name, status,
  tradable, marginable, shortable and fractionable. Optional increments,
  minimum order size and both margin requirements are decimal strings.
  Attributes are a string array. CUSIP may be null. Ignore deprecated numeric
  maintenance_margin_requirement. Both response exchange vocabularies include
  empty text and venues outside the exchange filter.
* Position requires all 17 properties identified as required by the pin,
  including all return, valuation and price fields, plus optional qty_available.
  See Positions Haddock for each field. Swap, event outcome and separate USD
  projection are excluded. Values have no assumed currency.
* Order requires the notional key (possibly null), type and time_in_force.
  Deprecated order_type cannot substitute. Do not infer identity or submission
  eligibility from a sparse result. Present id, asset_id and group_id require
  UUIDs except the parent exception below. client_order_id has only the schema
  maximum on reads. Group role and UUID are independent. Present submitted_at,
  updated_at and filled_qty cannot be null. Quantity, fill time, average fill
  price, limit, stop and legs distinguish omission from null.
* Empty order_class is a known simple spelling. Only an explicit mleg parent
  can carry `Placeholder` for empty symbol, asset_id, asset_class or side.
  This narrow exception follows the audited MultilegOptions examples over
  Order's minLength, format and enums. Never use placeholders as lookup keys.
  Neither legs nor qty is made mandatory by prose. Each OrderLeg needs a
  nonempty symbol, type, time_in_force, side and nullable notional and qty.
  Empty leg type becomes unknown only under mleg. Optional leg id, group,
  status, filled quantity and limit/stop fields follow the leg schema.
  Child legs may be absent, null or an empty array only. Ignore ratio_qty.
* `Decimal.decimalText` recovers the original string including minus and scale.
  Accept ASCII digits with optional leading minus and optional point between
  digits. No numbers, exponent, plus, whitespace or rounding. The local
  64-character total includes sign and point. Read amounts tolerate more than
  nine fractional digits despite order submission prose.

`Failure` carries status and a safe category. Distinguish invalid 200,
other 2xx, redirects, 401, 403, 404, 429, other 4xx, 5xx and unexpected
statuses. Ignore error bodies. Even 404 does not establish a closed position.
Success and throttling retain optional case-insensitive X-RateLimit-Limit,
-Remaining and -Reset hints (per-minute counts and UNIX seconds).
Parse unsigned Word64 decimal with optional outer space or tab. Ignore missing,
invalid or conflicting hints and remaining above a known limit. Stop on
throttling or known exhaustion. No hint grants permission to retry.

The companion alpaca-trading-client repeats the allowlist check, verifies
paper TLS, bounds time and size, protects credentials and rejects redirects.
Use alpaca-trading-demo for the offline walkthrough.
Do not log identifiers, queries, bodies, headers, balances or raw exceptions.
This library is pure. The Demo maintainer verified all nine read operations
against a paper account on 29 December 2026 using selected inputs. The
walkthrough and package tests use synthetic data. Other filter and lookup
choices remain unverified. Paper simulation cannot establish live execution
quality.
The candidate also exposes the pure `Alpaca.Trading.TradeUpdates` decoder for
assembled synthetic JSON messages. It bounds byte length and JSON depth,
rejects invalid UTF-8 and duplicate keys, and uses the existing sparse Order
projection. The enclosing order UUID is the only attribution key. Execution
amounts remain separate from cumulative fields. The module supplies exact
decimal comparison and a completeness check for reconciliation. It opens
no sockets. Wallets and mutations are outside the package scope.

## Install from source archives

This independent project is not affiliated with or endorsed by Alpaca.
See the [MIT license](LICENSE) for original project material. Use verified
0.1.0.0 source archives supplied together, with the prepared caches and
tool versions below. This procedure uses local archives. In a fresh directory
inside a loopback-only environment without credentials, set ARCHIVES to
the absolute archive directory. Check all SHA-256 values against a trusted
manifest before unpacking. Use one offline-consumer at a time.

```sh
set -eu
for pkg in alpaca-trading-api; do
    mkdir "$pkg"
    tar -xzf "$ARCHIVES/$pkg-0.1.0.0.tar.gz" -C "$pkg" --strip-components=1
done
cp -R alpaca-trading-api/examples/offline-consumer caller
echo 'packages: alpaca-trading-api caller' > cabal.project
cabal build --offline all
cabal run --offline exe:offline-consumer
```

For your own application, replace caller with your package directory
in cabal.project. In its component, add `alpaca-trading-api >= 0.1.0.0 && < 0.2` to
build-depends. The API needs no Client or Demo dependency.
Keep the caller's own LICENSE when copying or packaging it separately.
Raw Haddock builds are local inspection output. They can include build
paths, third-party scripts, styles and remote resource references. Review
and stage documentation separately before sharing.

## Reproduce the package checks

Use Linux with unprivileged user and network namespaces, procfs, Bash,
util-linux, coreutils, awk, grep, tar and cmark-gfm. Use GHC 9.10.3 with
Haddock and Cabal Simple, Stack 3.11.1 with the shipped LTS 24.67 lock,
Hpack 0.39.6 and cabal-install 3.16.1.0. Supply prepared Stack and Cabal
caches for this manifest including tests. Before disconnecting, prepare
the source check tools with the shipped `stack-source-checks.yaml` plan.

```bash
stack --stack-yaml stack-source-checks.yaml --system-ghc --no-install-ghc \
  --lock-file=error-on-write build --no-copy-bins archive-inventory haddock-bundles cabal-origin
```

Set STACK_ROOT and CABAL_DIR if
outside the home directory. Choose an absolute writable executable TMPDIR
outside the clean source tree with room for retained builds.

Run `bash scripts/verify.sh` from the source root. The script starts a
network namespace, verifies only loopback exists with no external routes,
and clears inherited application settings. It needs no active interface.
It checks the source inventory with the pinned Haskell checker before
and after each build and validates local Markdown links in the fresh
Cabal extract. It checks both Hpack outputs and cabal check, runs locked Stack with
-Werror and offline Cabal build/test, then repeats from cabal sdist.
The pinned Cabal plan reader verifies the library origin in the extracted
source and copies only selected library registrations into an isolated database
beside GHC's global packages, installs the extracted library with Cabal
Simple, binds the copied consumer to that unit and runs it from an empty
directory. Compile-fail logs must identify the expected failure after a
positive control. Stack builds local HTML and Hoogle without dependency
docs. Cabal builds Hackage-format docs. The Haskell verifier checks both
outputs against the installed library and runs the packaged guide example
offline. The pinned Haddock tool checks local links and anchors in a
temporary copy of each output.

The printed evidence directory retains source and doc hashes, package plans,
member lists, unit registration and installed binaries. Replay the caller
from its empty directory with `../installed/bin/offline-consumer`.
A clean run ends with `PASS archive replay`. Verify the source hash against
the separately recorded review digest before relying on any replay.
For intentional edits regenerate both Cabal files with `hpack --force` in
their package directories and update the reviewed inventory as described
in [the ledger](FIXTURES.md). Keep all build products out of the source set.

### Python guard

CI checks the Git index and freshly built Cabal and Stack source distributions
against the empty policy in `.python-guard.jsonl`. To reproduce the check from
a clean checkout, set `BASE` to the full target commit and `OUT` to a fresh
absolute directory outside the checkout.

```sh
cabal sdist --output-directory="$OUT/cabal"
stack --system-ghc --no-install-ghc --lock-file=error-on-write sdist . --tar-dir "$OUT/stack"
archive=alpaca-trading-api-0.1.0.0.tar.gz
bash scripts/check-python.sh "$BASE" "$OUT/cabal/$archive" "$OUT/stack/$archive"
```
