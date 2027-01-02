# Using Trading reads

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
| Clock.marketClocks | `/v3/clock` | [MarketClock] (unreleased) |
| Assets.assets | `/v2/assets` | [Asset] |
| Assets.asset | `/v2/assets/{symbol_or_asset_id}` | Asset |
| Positions.positions | `/v2/positions` | [Position] |
| Positions.position | `/v2/positions/{symbol_or_asset_id}` | Position |
| Orders.orders | `/v2/orders` | [Order] |
| Orders.order | `/v2/orders/{order_id}` | Order |
| Orders.orderByClientId | `/v2/orders:by_client_order_id` | Order |

On main, `Clock.marketClocks ["NYSE", "LSE"] Nothing` requests clock
snapshots for two markets. Pass `[]` to omit the markets parameter.
A timestamp such as `Just "2026-11-27T12:45:00-05:00"` selects an instant.
The returned `ClockTimestamp` preserves the offset and all fractional
digits. Only announced positive leap seconds in the pinned IANA table
are accepted. Future insertions require an update. Read `clockTimestampText` to
recover the validated text. Equality compares spellings. Success decoding
rejects duplicate object keys throughout the document. Extra fields can
contain nested metadata. The transport must bound the response size.
Match results by market identity. A market day can include a closed phase,
and a shortened session can close earlier than usual. Preserve an unfamiliar
phase as unknown. Only synthetic replies were checked for this route.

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

## US Trading coverage on 31 December 2026

Updated 2 January 2027 for the offline v3 clock contract.

This inventory follows the Trading section of the [US reference](https://docs.alpaca.markets/us/llms.txt).
Each method links to its schema. The 58 HTTP operations include one SSE
subscription. The Trading WebSocket is counted separately. A listed paper
server indicates a candidate for verification. Account permission and a
successful call are separate questions.

- **Paper** shows prior evidence (yes), a documented server only (listed),
  a deprecated route (legacy) or an explicit exclusion (no). The schemas
  include the paper server even on legacy and excluded rows. The route
  descriptions take precedence. Specialist permissions remain unverified.
- **Permission** names the action or product prerequisite. Use paper
  credentials and check account restrictions, approval level and instrument
  eligibility before assuming access. No account was queried for this audit.
- The v3 clock row records a pure GET and synthetic response tests. Transport and provider verification are separate.
- **Code** distinguishes a typed GET and Client dispatch (read), pure
  lifecycle evidence types with test-only commands (model), and a gap (none).
- **Replay** identifies the unchanged installed caller (nine), scripted
  lifecycle cases (fixture), or no corresponding test (none).
- **Account** records the [29 December Demo check](https://github.com/black-belt-badger/alpaca-trading-demo/blob/a72e8536e031e565490cc270b67857dc70ce35ca/GUIDE.md#L280-L285)
  per operation. This covers one account and selected inputs. A dash means
  there is no verification claim. **Hackage** is the released API version.

| Method and route | Paper | Permission | Code | Replay | Account | Hackage |
|---|---|---|---|---|---|---|
| [GET `/v2/account`](https://docs.alpaca.markets/us/reference/getaccount-1.md) | yes | account read | read | nine | pass | 0.1.0.0 |
| [GET `/v2/assets`](https://docs.alpaca.markets/us/reference/get-v2-assets-1.md) | yes | asset read | read | nine | pass | 0.1.0.0 |
| [GET `/v2/assets/{symbol_or_asset_id}`](https://docs.alpaca.markets/us/reference/get-v2-assets-symbol_or_asset_id.md) | yes | asset read | read | nine | pass | 0.1.0.0 |
| [GET `/v2/options/contracts`](https://docs.alpaca.markets/us/reference/get-options-contracts.md) | listed | options reference | none | none | — | — |
| [GET `/v2/options/contracts/{symbol_or_id}`](https://docs.alpaca.markets/us/reference/get-option-contract-symbol_or_id.md) | listed | options reference | none | none | — | — |
| [GET `/v2/corporate_actions/announcements/{id}`](https://docs.alpaca.markets/us/reference/get-v2-corporate_actions-announcements-id-1.md) | legacy | retired scope | none | none | — | — |
| [GET `/v2/corporate_actions/announcements`](https://docs.alpaca.markets/us/reference/get-v2-corporate_actions-announcements-1.md) | legacy | retired scope | none | none | — | — |
| [POST `/v2/orders`](https://docs.alpaca.markets/us/reference/postorder.md) | listed | trade | model | fixture | — | — |
| [GET `/v2/orders`](https://docs.alpaca.markets/us/reference/getallorders-1.md) | yes | order read | read | nine | pass | 0.1.0.0 |
| [DELETE `/v2/orders`](https://docs.alpaca.markets/us/reference/deleteallorders-1.md) | listed | trade | none | none | — | — |
| [GET `/v2/orders:by_client_order_id`](https://docs.alpaca.markets/us/reference/getorderbyclientorderid.md) | yes | order read | read | nine | pass | 0.1.0.0 |
| [GET `/v2/orders/{order_id}`](https://docs.alpaca.markets/us/reference/getorderbyorderid-1.md) | yes | order read | read | nine | pass | 0.1.0.0 |
| [PATCH `/v2/orders/{order_id}`](https://docs.alpaca.markets/us/reference/patchorderbyorderid-1.md) | listed | trade | model | fixture | — | — |
| [DELETE `/v2/orders/{order_id}`](https://docs.alpaca.markets/us/reference/deleteorderbyorderid-1.md) | listed | trade | model | fixture | — | — |
| [GET `/v2/positions`](https://docs.alpaca.markets/us/reference/getallopenpositions.md) | yes | positions read | read | nine | pass | 0.1.0.0 |
| [DELETE `/v2/positions`](https://docs.alpaca.markets/us/reference/deleteallopenpositions-1.md) | listed | trade | none | none | — | — |
| [GET `/v2/positions/{symbol_or_asset_id}`](https://docs.alpaca.markets/us/reference/getopenposition-1.md) | yes | positions read | read | nine | pass | 0.1.0.0 |
| [DELETE `/v2/positions/{symbol_or_asset_id}`](https://docs.alpaca.markets/us/reference/deleteopenposition-1.md) | listed | trade | none | none | — | — |
| [POST `/v2/positions/{symbol_or_contract_id}/exercise`](https://docs.alpaca.markets/us/reference/optionexercise.md) | listed | options approval and long holding | none | none | — | — |
| [POST `/v2/positions/{symbol_or_contract_id}/do-not-exercise`](https://docs.alpaca.markets/us/reference/optiondonotexercise.md) | listed | options approval and long holding | none | none | — | — |
| [GET `/v2/account/portfolio/history`](https://docs.alpaca.markets/us/reference/getaccountportfoliohistory-1.md) | listed | portfolio read | none | none | — | — |
| [GET `/v2/watchlists`](https://docs.alpaca.markets/us/reference/getwatchlists-1.md) | listed | watchlist read | none | none | — | — |
| [POST `/v2/watchlists`](https://docs.alpaca.markets/us/reference/postwatchlist-1.md) | listed | watchlist write | none | none | — | — |
| [GET `/v2/watchlists/{watchlist_id}`](https://docs.alpaca.markets/us/reference/getwatchlistbyid-1.md) | listed | watchlist read | none | none | — | — |
| [PUT `/v2/watchlists/{watchlist_id}`](https://docs.alpaca.markets/us/reference/updatewatchlistbyid-1.md) | listed | watchlist write | none | none | — | — |
| [POST `/v2/watchlists/{watchlist_id}`](https://docs.alpaca.markets/us/reference/addassettowatchlist-1.md) | listed | watchlist write | none | none | — | — |
| [DELETE `/v2/watchlists/{watchlist_id}`](https://docs.alpaca.markets/us/reference/deletewatchlistbyid-1.md) | listed | watchlist write | none | none | — | — |
| [GET `/v2/watchlists:by_name`](https://docs.alpaca.markets/us/reference/getwatchlistbyname-1.md) | listed | watchlist read | none | none | — | — |
| [PUT `/v2/watchlists:by_name`](https://docs.alpaca.markets/us/reference/updatewatchlistbyname-1.md) | listed | watchlist write | none | none | — | — |
| [POST `/v2/watchlists:by_name`](https://docs.alpaca.markets/us/reference/addassettowatchlistbyname-1.md) | listed | watchlist write | none | none | — | — |
| [DELETE `/v2/watchlists:by_name`](https://docs.alpaca.markets/us/reference/deletewatchlistbyname-1.md) | listed | watchlist write | none | none | — | — |
| [DELETE `/v2/watchlists/{watchlist_id}/{symbol}`](https://docs.alpaca.markets/us/reference/removeassetfromwatchlist-1.md) | listed | watchlist write | none | none | — | — |
| [GET `/v2/account/configurations`](https://docs.alpaca.markets/us/reference/getaccountconfig-1.md) | listed | settings read | none | none | — | — |
| [PATCH `/v2/account/configurations`](https://docs.alpaca.markets/us/reference/patchaccountconfig-1.md) | listed | settings write | none | none | — | — |
| [GET `/v2/account/activities`](https://docs.alpaca.markets/us/reference/getaccountactivities-2.md) | listed | activity read | none | none | — | — |
| [GET `/v2/account/activities/{activity_type}`](https://docs.alpaca.markets/us/reference/getaccountactivitiesbyactivitytype-1.md) | listed | activity read | none | none | — | — |
| [GET `/v2/calendar`](https://docs.alpaca.markets/us/reference/legacycalendar.md) | listed | market hours | none | none | — | — |
| [GET `/v2/clock`](https://docs.alpaca.markets/us/reference/legacyclock.md) | yes | market hours | read | nine | pass | 0.1.0.0 |
| [GET `/v3/calendar/{market}`](https://docs.alpaca.markets/us/reference/calendar-2.md) | listed | market hours | none | none | — | — |
| [GET `/v3/clock`](https://docs.alpaca.markets/us/reference/clock-1.md) | listed | market hours | pure GET | synthetic clocks | — | — |
| [GET `/v2/wallets`](https://docs.alpaca.markets/us/reference/listcryptofundingwallets.md) | listed | crypto funding | none | none | — | — |
| [GET `/v2/wallets/transfers`](https://docs.alpaca.markets/us/reference/listcryptofundingtransfers.md) | listed | crypto funding | none | none | — | — |
| [GET `/v2/wallets/transfers/{transfer_id}`](https://docs.alpaca.markets/us/reference/getcryptofundingtransfer.md) | listed | crypto funding | none | none | — | — |
| [GET `/v2/wallets/whitelists`](https://docs.alpaca.markets/us/reference/listwhitelistedaddress.md) | listed | crypto funding | none | none | — | — |
| [POST `/v2/wallets/whitelists`](https://docs.alpaca.markets/us/reference/createwhitelistedaddress.md) | listed | crypto funding | none | none | — | — |
| [DELETE `/v2/wallets/whitelists/{whitelisted_address_id}`](https://docs.alpaca.markets/us/reference/deletewhitelistedaddress.md) | listed | crypto funding | none | none | — | — |
| [GET `/v2/wallets/fees/estimate`](https://docs.alpaca.markets/us/reference/getcryptotransferestimate.md) | listed | crypto funding | none | none | — | — |
| [GET `/v2/wallets/travel-rule/vasps`](https://docs.alpaca.markets/us/reference/searchvasps-1.md) | listed | crypto funding | none | none | — | — |
| [PATCH `/v2/wallets/whitelists/{whitelisted_address_id}/travel-rule-info`](https://docs.alpaca.markets/us/reference/updatewhitelistedaddresstravelruleinfo-1.md) | listed | crypto funding | none | none | — | — |
| [POST `/v2/tokenization/mint`](https://docs.alpaca.markets/us/reference/posttokenizationmint.md) | listed | authorized participant | none | none | — | — |
| [GET `/v2/tokenization/requests`](https://docs.alpaca.markets/us/reference/gettokenizationrequests.md) | listed | authorized participant | none | none | — | — |
| [GET `/v2/tokenization/requests/{tokenization_request_id}`](https://docs.alpaca.markets/us/reference/gettokenizationrequest.md) | listed | authorized participant | none | none | — | — |
| [GET `/v2/tokenization/requests:by_client_request_id`](https://docs.alpaca.markets/us/reference/gettokenizationrequestbyclientrequestid.md) | listed | authorized participant | none | none | — | — |
| [GET `/v1/locates`](https://docs.alpaca.markets/us/reference/listlocates.md) | no | stock borrow | none | none | — | — |
| [POST `/v1/locates`](https://docs.alpaca.markets/us/reference/createlocates.md) | no | stock borrow | none | none | — | — |
| [GET `/v1/locates/{locate_id}`](https://docs.alpaca.markets/us/reference/getlocate.md) | no | stock borrow | none | none | — | — |
| [GET `/v1/locates/quotes`](https://docs.alpaca.markets/us/reference/listlocatequotes.md) | no | stock borrow | none | none | — | — |
| [GET `/v2beta1/events/activities`](https://docs.alpaca.markets/us/reference/subscribetoactivitiessse.md) | listed | activity stream | none | none | — | — |

### Order submission by asset and class

The [submission schema](https://docs.alpaca.markets/us/reference/postorder.md)
describes the following combinations. Check the rules for each order type,
time in force, session and quantity separately. No submission is shipped or
verified on an account. Only the first row has a synthetic lifecycle, restricted
to a whole-share day limit order.

| Asset | Order class | Types in the reference | Paper and eligibility |
|---|---|---|---|
| US equity | simple | market, limit, stop, stop_limit, trailing_stop | Check tradability and buying power |
| US equity | bracket, oco, oto | Conditional legs with class-specific constraints | Check leg rules separately |
| US option | simple | market, limit, stop, stop_limit | Requires eligible contract and options approval |
| US option | mleg | market, limit | Check strategy level and individual legs |
| Crypto | simple | market, limit, stop_limit | Check crypto eligibility and pair |
| Event contract | simple | limit | Paper only in the schema, check eligibility |
| IPO (`ipo`) | empty (simple in the example) | market buy, notional, GTC indication of interest | Paper availability unverified |
| Crypto perpetual (`crypto_perp`) | unspecified | No submission mapping established | Derivatives access unverified |
| Treasury (`treasury`) and corporate (`corporate`) | unspecified | No submission mapping established | Fixed-income access unverified |
| Global equity (`global_equity`) | unspecified | No submission mapping established | Regional eligibility unverified |
| US index (`us_index`) | reference data | No submission mapping established | Discovery only in this inventory |
| Equity chain (`us_equity_chain`) | unspecified | No submission mapping established | Specialist availability unverified |

An empty class denotes simple where supported. The IPO order asset class
differs from the IPO asset attribute. Asset discovery, including index metadata,
does not establish tradability. Fractional, notional, extended-hours and
short-sale behavior all need separate evidence.

### Evidence by class and outstanding gaps

The read vocabulary in `Alpaca.Trading.Wire` includes all eleven asset
tokens above. The first four asset names correspond to `us_equity`,
`us_option`, `crypto` and `event_contract`. The assets and orders list
filters accept those tokens, including the specialist values. The assets
list restricts exchange filtering to equities and indices. This validates
request spelling only. The December account check covers **only the nine GET rows
marked pass**. No class-specific account evidence was recorded.

The following table separates released read support from synthetic writes.
Every asset token has a list-orders query test in `test/Requests.hs`.
The replay column lists additional examples in the consumer or
`test/Main.hs`. A dash indicates no additional example claimed. A token
test alone does not establish a complete response or an eligible order.

| Asset or order class | Implemented read | Additional offline replay | Paper account by class | Hackage read | Write evidence |
|---|---|---|---|---|---|
| us_equity | filter and projection | position | — | 0.1.0.0 | simple day limit model only |
| us_option | filter and projection | order field | — | 0.1.0.0 | none |
| crypto | filter and projection | asset | — | 0.1.0.0 | none |
| crypto_perp | filter and projection | asset | — | 0.1.0.0 | none |
| event_contract | filter and partial projection | — | — | 0.1.0.0 | none |
| treasury | filter and token | — | — | 0.1.0.0 | none |
| corporate | filter and token | — | — | 0.1.0.0 | none |
| global_equity | filter and token | — | — | 0.1.0.0 | none |
| us_index | filter and token | index exchange query | — | 0.1.0.0 | none |
| us_equity_chain | filter and token | — | — | 0.1.0.0 | none |
| ipo | filter and token | — | — | 0.1.0.0 | none |
| simple or empty | order class token | empty class | — | 0.1.0.0 | equity model only |
| bracket | order class token | nested fields | — | 0.1.0.0 | none |
| oco | order class token | — | — | 0.1.0.0 | none |
| oto | order class token | — | — | 0.1.0.0 | none |
| mleg | class and one leg level | placeholder parent and legs | — | 0.1.0.0 | none |

No write is published. The model runs only against synthetic fixtures.

- The original installed consumer exercises a crypto asset, a US equity
  position and sparse market orders with no asset or order class. Both
  order lookups and the list therefore remain unverified per class.
- The API contract tests add synthetic `crypto_perp` asset data, an equity
  position and order projections including `us_option`, `bracket`, empty
  class and `mleg` placeholders. These are field tests. They do not prove
  any submission combination is accepted. Dedicated per-class round trips,
  including OCO and OTO, remain open for all three order reads.
- Event contract orders require `event_outcome` (`yes` or `no`) in addition
  to `side` (`buy` or `sell`). The current position and order projections
  omit `event_outcome`. They cannot distinguish both holdings
  reliably. Exercise and do-not-exercise instructions are separate option
  operations. Both reject short positions. Exercise requests between market
  close and midnight are also rejected. Neither follows from reading positions.
- Replacement needs its own eligibility matrix. IPO indications alone can
  be replaced using `notional`, mutually exclusive with `qty`. Fractional
  equity quantity changes and non-IPO notional replacements are excluded.
  Verify the successor after a price change and confirm cancellation against
  a competing fill. The model covers synthetic equity evidence only.
- Bulk cancellation and bulk position close both need per-item handling
  of HTTP 207. A single close-all response can contain successful closing
  orders and individual failures. Preserve each status and error and
  reconcile outstanding positions separately.

### Specialist operations

- A wallet lookup without an asset lists existing wallets. Supplying an
  asset to `GET /v2/wallets` can create a wallet. Exclude that variant
  from read-only rehearsals. Withdrawal address changes need separate
  permission, chain and travel-rule checks. A fee estimate does not transfer
  funds.
- Minting needs authorized participant access. Test a distinct
  `Idempotency-Key` per logical mint. Repeating the same key and body
  returns the original request. A changed body under that key yields 422.
  Use the client request ID lookup when the outcome is unclear. Never
  assume an unkeyed retry is safe.
- All four locate descriptions exclude paper accounts. Their presence
  under a shared server list does not override this restriction.
- Activity SSE needs a streaming consumer. Choose a timestamp or an ID
  cursor, never both. An end bound requires the matching start cursor.
  Without a start cursor there is no history. A bounded query ends at its
  cutoff. Check continuity separately from order WebSocket recovery.

### Streams and remaining work

The [paper WebSocket](https://docs.alpaca.markets/us/docs/websocket-streaming)
uses `wss://paper-api.alpaca.markets/stream` and an acknowledged
`trade_updates` subscription. Main includes a pure decoder and Client loopback
recovery. Tests cover a lost fill and a REST snapshot. Paper account stream
access is unverified and the feature is unreleased. The beta activity SSE
route above needs its own implementation and access check.

1. Complete one equity day limit workflow. Check a lost submission reply
   by client ID, replacement and cancellation races, then confirm the final
   order through REST. A snapshot cannot recreate missed individual fills.
2. Extend reads to portfolio, activities, calendar,
   settings, watchlists and option contracts. Track watchlist and settings
   writes, bulk actions, position closes and options instructions separately.
3. Leave locates outside paper scope. Use Market Data for the successor
   to legacy corporate announcements. Keep crypto funding, tokenization
   and other specialist permissions separate from ordinary paper trading.

The offline verification script checks the released caller's four source
files against the 0.1.0.0 archive, then builds and runs that caller against
the candidate installed package. The nine operations are a compatibility
baseline. They do not measure asset, parameter or order-class coverage.

## Day limit buy contract

Unreleased. In `Alpaca.Trading.OrderLifecycle`, prepare a `SubmitLimit`
with `prepareDayLimitBuy`. Reserve a fresh, case-sensitive client ID
(1–64 ASCII letters, digits or hyphens) and verify that the symbol names
an eligible US equity before use. Symbols accept uppercase ASCII letters
and at most one interior dot or hyphen, up to 16 characters. Shares and
price in cents must each be positive and fit a signed 64-bit integer.
Other intents and invalid inputs return `Left InvalidIntent`.

The opaque result fixes a simple buy, day duration and regular hours.
`submissionBody` renders exact POST bytes. `submissionLookup` uses that
same ID for recovery. The source archive freezes this exchange in `test/Submission.hs`.

Request to `POST /v2/orders`

```json
{"symbol":"FIXTURE-A","qty":"10","limit_price":"10.00","side":"buy","type":"limit","time_in_force":"day","order_class":"simple","extended_hours":false,"client_order_id":"fixture-submit"}
```

Synthetic 200 response

```json
{"id":"00000000-0000-4000-8000-000000000002","client_order_id":"fixture-submit","symbol":"FIXTURE-A","asset_class":"us_equity","qty":"10","limit_price":"10.00","side":"buy","type":"limit","time_in_force":"day","order_class":"simple","extended_hours":false,"notional":null,"status":"new","filled_qty":"0","filled_avg_price":null,"updated_at":"2026-01-02T03:04:01Z"}
```

`submissionEvidence` checks identity, terms, lineage, status and fills
at the reported instant. `submissionDenied` recognizes only a complete
403 with only code 40310000 and message `insufficient buying power`. Ambiguous results never authorize a retry.
These functions perform no I/O, reservation, risk checks or dispatch.

## Price replacement and cancellation

Unreleased, pure contracts for one original and one successor. Bind a
fresh original GET to the expected buy and UUID with `trackOrder`.
Use `prepareReplacement` with a fresh client ID and a new limit in cents.
This subset changes only the price of an unfilled order in the new state.
It refuses reused IDs, unchanged prices, invalid amounts and other states.
Reserve IDs and serialize writes outside the library.

`replacementId` identifies a candidate even if the PATCH reply omits the predecessor.
`confirmReplacement` takes that reply and two GET bodies, original first.
The original must be replaced with zero fills and link to a successor
that points back and has advanced beyond acceptance. A rejected successor
leaves the original's observed fills intact, including partial fills.
If the PATCH reply was lost, use `replacementLookup` for the reserved
successor ID and `recoverReplacement` with the two REST bodies. No
receipt is inferred and the PATCH must not be repeated. Missing, stale, mismatched
or contradictory evidence cannot confirm a pair. Replacement
confirmation requires compatible observation times. The original can
continue to fill after rejection. A full-fill race requires explicit
`filled_at` before `failed_at`, with or without a PATCH receipt. Otherwise
both snapshots are retained with `Unresolved`. A later update time
alone cannot establish which event happened first.
A price change preserves the day expiration across both order UUIDs.
A later repeat observation cannot override an earlier conflicting one.

Use `cancelEligible` for a new or partially filled original or confirmed
successor. Feed each later GET through `cancellationEvidence` using the
last accepted snapshot. `cancellationResult` preserves the cumulative fill
on cancellation, expiration or a competing fill. Pending remains unresolved. A failed
cancellation can return to an open order with additional fills.
Cumulative averages must imply a positive incremental execution cost within the limit. Inconclusive rounded values may leave the result unresolved. A receipt alone never establishes the outcome. These functions do no I/O.
