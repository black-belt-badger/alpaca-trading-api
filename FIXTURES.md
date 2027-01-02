# Synthetic material and source inventory

[Guide](GUIDE.md) · [Overview](README.md)

Prepared by the package implementation worker, 2026-12-29.
All examples were invented for this package from the
field and validation rules of the dated Trading contract identified in
the guide. No provider samples, captured records, credentials, legacy
fixtures or legacy code are included. Original code, guides and synthetic material
are covered by the [MIT license](LICENSE). Protocol identifiers and
external specifications remain outside that grant.

| File | Material and origin |
|---|---|
| test/Changes.hs | Invented price change, predecessor and successor links and competing fills |
| test/Submission.hs | Invented day limit buy, exact JSON, matching reply and refusal cases |
| test/Main.hs | Invented response objects, malformed variants, dates, numeric boundaries, IDs, header and redaction controls |
| test/TradeUpdates.hs | Invented stream controls and account updates, bounded wire cases and independent exact decimal expectations |
| test-lifecycle/Fixtures.hs and test-lifecycle/Main.hs | Invented order objects, independent literal requests, virtual times and scripted fault cases |
| test/Requests.hs | Invented raw identifiers, CSV choices, times, Unicode separator and control cases, and expected escaped targets |
| examples/offline-consumer/app/Main.hs | Independently composed minimal JSON and nine expected targets |
| scripts/probes.sh | Local compile-only constructor, type and import probes with artificial inputs |
| GUIDE.md | Empty positions example and expected offline result |

The opt-in `paper-order-lifecycle` test suite exercises pure
`Alpaca.Trading.OrderLifecycle` contracts using a scripted in-process peer,
a virtual clock and a private restartable fixture journal. The test runner
requires a loopback-only Linux network namespace. From the package root,
with the locked Stack dependencies available locally, run:

```sh
unshare -Urn stack --system-ghc --no-install-ghc --lock-file=error-on-write \
  --jobs 2 test alpaca-trading-api:test:paper-order-lifecycle \
  --flag alpaca-trading-api:synthetic-lifecycle
```

The journal models process interruption through atomic file replacement and
exclusive process ownership. Its persistence checks cover process restart.
The peer executes only the local script. Mutation capabilities and the
coordinator are confined to this opt-in test suite.

There are no fixture files outside these enclosing sources. The following
SHA-256 inventory also covers code, verification scripts, notices and
package metadata. Hpack generates the Cabal files and Stack the lock.
The ledger excludes itself and the checkout-only ignore file and CI workflow. Review
changed bytes and record origin and rights before refreshing any entry.
Run `bash scripts/check-source.sh` from the source root to verify exact
membership and hashes. The source verifier also runs
`bash scripts/check-source.sh --markdown` from the clean archive extract
to check local guide links. Prepare the locked tools as described in the
[package checks](GUIDE.md#reproduce-the-package-checks).

The post-release cursor regression adds an invented invalid time bound.
The v3 clock cases use invented venue metadata, session dates and a shortened session.
Positive leap-second dates are taken from the [IANA tzdb leap-second list](https://data.iana.org/time-zones/tzdb/leapseconds), updated 6 July 2026. Convert its positive UTC insertion dates to Modified Julian Days.
Wire field names and formats follow the [clock specification](https://docs.alpaca.markets/us/reference/clock-1).


```
099f013904c29273e3968ba5787b370d7b10e868656195e1a7f44282248710d8  .python-guard.jsonl
869641b75151f65da17f658ab55398c27eb8d637705143f5240f77516b39c3db  CHANGELOG.md
9bf0c528de648431011f7621f0a36a096cd8ff19c65930dfa23dc339591ae045  GUIDE.md
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  LICENSE
b98acd4ade9825cf85ddaebca40b9238ed345444995a985fac6e09d164dcd122  README.md
f362dc3b8baca2916a4a58a8e61dc46192d6f99451d3d4c47acd1ed17d80a499  alpaca-trading-api.cabal
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
66e766ace207234065134ff44a9e4391805f36c24b0e619237a911378d614986  package.yaml
b8c76fbe03b2a9318c796dacc9085e22136c36e4569ee2b73bf2e2009dc13b2d  scripts/Documentation.hs
789e2a3843ac5291b7d5fec7aec9c071dc27d11cbbd96af8bbbc7d7d7c63a920  scripts/InstallPlan.hs
a530684a21b42679a4f9aec0fa0a27fa891838220cd2380b3c9d4ace4c7339c7  scripts/Inventory.hs
e7ea7abdad2d70783b213fc72f2d492ad9e5d448cb964b4a34102ddd67cd4a4d  scripts/check-python.sh
09782d9fca057e8adddebae15ca13304887caf9718d0277bdcaa6c3db57e80c6  scripts/check-source.sh
e698d20c059084e32813cd0086ea656c13e5f5c358d13d7f8031db2f804c0475  scripts/install.sh
f9a65f95b625a58cb2c772c93cf8ebc8ed92b2e8da0d3f70eec230df72479a8f  scripts/probes.sh
6f6e2d1bee611ea6b06fe85107d6b5b797e2884409cf233a7fbf522949e4b6bf  scripts/verify.sh
4d8debf92d7b7d06f7b15132dbf87d3ea849c2323487d880c5669bb6f9ccb3c2  src/Alpaca/Trading/Account.hs
3484d0e819b92ddd7b323025730ca9bfdb372b930b1e7cf7da3b81066fb7662a  src/Alpaca/Trading/Assets.hs
c9fd5646c14ea851c954d77f054b78cb46ae22f64844b67c4bb79af4710a9af1  src/Alpaca/Trading/Clock.hs
e7a7559e4ce1df56d7a5dbe8e0b3a712f8d7bbe130e8ca423f522f321a6aa0aa  src/Alpaca/Trading/Decimal.hs
5b024bb89d3ecdf1c703370c179d7d5daeaa3cc7c45daa8af5ed9f3fc77a5a65  src/Alpaca/Trading/Internal.hs
b1ff411d4317721a32e2547f51ca9b3f40087a9f889da4eaa1fbf53318000510  src/Alpaca/Trading/OrderLifecycle.hs
a1494d0de7bcb29d857c19d59a38ac5debfe4b7b804547e176f3937746bb11a7  src/Alpaca/Trading/Orders.hs
2d5ac915bc225d8aacda3dbb3e77cd5bae3e972cfeba6f24dc88e8e31f74885f  src/Alpaca/Trading/Positions.hs
e67aa5055ddb9263b8cf1b260405a348f69c05e6c6c3ea4472f623ae13b84d2e  src/Alpaca/Trading/Read.hs
fcbbc98c5564857c8d6f3b7515b87de8fd3b9b77915daa71ad63de863895596a  src/Alpaca/Trading/StrictJSON.hs
ffba5b23723e7af5e606350226c0e7e1fd305abd1eadda4a6e139e9cfa53b6ee  src/Alpaca/Trading/TradeUpdates.hs
35265f76274352cebc48effb852aee60d1ceee2878a5b0ec5945f50b75d6c3eb  src/Alpaca/Trading/Wire.hs
6aed91d976ee73499b447849d2d4ff2bdfa79903a0f648d3e8f5e0fa57114562  stack-source-checks.yaml
19eae3b5ec2d2746fdb44c03d2ec5d7562beec64ea3c3ac03e9c69629d2e5fa6  stack-source-checks.yaml.lock
a9a1668cb5a553b20f97cbc14a654ae7015d2ea36feaac7a3edf528f11dcebf0  stack.yaml
406cfa57ffb3de7602256148e5105bd78ab13304a8de11e6b8c91f67c26b7a18  stack.yaml.lock
237d24f4b4669234965c45cfa3910eb2b1ab9f8c7dc52f7e43a0562eb24e268f  test-lifecycle/Fixtures.hs
7ff93b5ddb55568f9e3497bd8cf853be651b6878a75bb0acf4afefa76b02f9b4  test-lifecycle/Journal.hs
48545c27adc95633b211f054d7da04d97eff8ee1cdba691d0da9692817b5a4b4  test-lifecycle/Ledger.hs
1bdb3e0c2ac234d1d26c94fb8401a9d56deed4bfbb636993486ce9d19e6b3b82  test-lifecycle/Lifecycle.hs
2240ce28d14c87f42912ac37b1f15940a07d10c6e5e2e476dee4bef556c701d3  test-lifecycle/Main.hs
7aa4ef9c6a1384ab794b96b0fea1982aca448f0495c7b8eaaea4bc6e1eafea16  test-lifecycle/Peer.hs
a1ceeb6af09d97cebfc19c955c5af3f8e50ecd9e66d2083e0a76ab407bf6b750  test/Changes.hs
c6b715e33fea330da630ca0416505ae8d4c4f5ea5d722fd0d4571b2df1b9ba3b  test/Main.hs
8c1a27ae3559f87aec69629daa52b976ce2d1a26c7419fcbeebfdc55d6fa8440  test/Requests.hs
4101f4fcf383348f51cf9c9d664c8941211c8038abc419f56a432f70b4058c6d  test/Submission.hs
cd0b210e94b36fbcf3be1824f648e3d934b7da514b2dafda428d74080fa6e602  test/TradeUpdates.hs
```
