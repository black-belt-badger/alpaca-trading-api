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
| test/Main.hs | Invented response objects, malformed variants, dates, numeric boundaries, IDs, header and redaction controls |
| test/TradeUpdates.hs | Invented stream controls and account updates, bounded wire cases and independent exact decimal expectations |
| test/Requests.hs | Invented raw identifiers, CSV choices, times, Unicode separator and control cases, and expected escaped targets |
| examples/offline-consumer/app/Main.hs | Independently composed minimal JSON and nine expected targets |
| scripts/probes.sh | Local compile-only constructor, type and import probes with artificial inputs |
| GUIDE.md | Empty positions example and expected offline result |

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

```
afc2cf9283e0b42af2d7942852fbd283bda8ff8d69c8b69a87d8342d337c4336  CHANGELOG.md
fbe5e48b92dad2f98d59f3b39aee199c4879a362f663c0b0dbefb42d5d305a5b  GUIDE.md
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  LICENSE
5dc086d3c32b6349d23d21580e28741dbb583c7b43a968fc3f4c6fbb39663d57  README.md
3c9c6c86ef88b8c8e2b589461cf6f7444b9ffb60967db6d665650f80b4d9b2a9  alpaca-trading-api.cabal
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
0bf4d1a395f0b3d80b6342ce3d0ca0242b683747e1bd5f16661384a47d30ef78  package.yaml
35b7281bdb278c5c8d97cdeb0a3f400409e3b1619907fa3088f708eab7483cbf  scripts/Documentation.hs
a530684a21b42679a4f9aec0fa0a27fa891838220cd2380b3c9d4ace4c7339c7  scripts/Inventory.hs
09782d9fca057e8adddebae15ca13304887caf9718d0277bdcaa6c3db57e80c6  scripts/check-source.sh
7d863fe854e6b1134474523810e0b9db11f494c5aceee8279e885627b96b7015  scripts/install.sh
f9a65f95b625a58cb2c772c93cf8ebc8ed92b2e8da0d3f70eec230df72479a8f  scripts/probes.sh
05b30b98b756c46c6029e9e6488a4dce21f25eb725151ea9c1c6fc1377d49ee5  scripts/verify.sh
4d8debf92d7b7d06f7b15132dbf87d3ea849c2323487d880c5669bb6f9ccb3c2  src/Alpaca/Trading/Account.hs
3484d0e819b92ddd7b323025730ca9bfdb372b930b1e7cf7da3b81066fb7662a  src/Alpaca/Trading/Assets.hs
8d9b4cc7e9d07faa0be3204f761217623c1be0011da28ea445a830ee582829f9  src/Alpaca/Trading/Clock.hs
e7a7559e4ce1df56d7a5dbe8e0b3a712f8d7bbe130e8ca423f522f321a6aa0aa  src/Alpaca/Trading/Decimal.hs
40ed844dc9121c518d49840254b307a305edbebdc7f3a38770d3376a44c69664  src/Alpaca/Trading/Internal.hs
a1494d0de7bcb29d857c19d59a38ac5debfe4b7b804547e176f3937746bb11a7  src/Alpaca/Trading/Orders.hs
2d5ac915bc225d8aacda3dbb3e77cd5bae3e972cfeba6f24dc88e8e31f74885f  src/Alpaca/Trading/Positions.hs
a6e36885263e68663855fbabea9357afd8b6f30a4e709b2d92e3ff6079339c45  src/Alpaca/Trading/Read.hs
a745071de5e4d09ec54e68e79047dd43099361372ab36e06507d1809fce0dbe9  src/Alpaca/Trading/TradeUpdates.hs
35265f76274352cebc48effb852aee60d1ceee2878a5b0ec5945f50b75d6c3eb  src/Alpaca/Trading/Wire.hs
2a01df298110e2f73d2cc30b5fd67e12bf4707361a42545e2f2ba485509adbf5  stack-source-checks.yaml
73f8657f71de2c18b8e783525f5976875b2f2eb36f0691c143e70ced520c4d80  stack-source-checks.yaml.lock
a9a1668cb5a553b20f97cbc14a654ae7015d2ea36feaac7a3edf528f11dcebf0  stack.yaml
406cfa57ffb3de7602256148e5105bd78ab13304a8de11e6b8c91f67c26b7a18  stack.yaml.lock
23809656738b66d23c1b1b8deb478be8519e9a0edb5f9dd74a85334af2412fb6  test/Main.hs
5772ded4183e72690401ba48e1b1f8b143ba92245101c4b97f9ac51044ac8904  test/Requests.hs
cd0b210e94b36fbcf3be1824f648e3d934b7da514b2dafda428d74080fa6e602  test/TradeUpdates.hs
```
