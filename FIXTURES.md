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
| test/Requests.hs | Invented raw identifiers, CSV choices, times, Unicode separator and control cases, and expected escaped targets |
| examples/offline-consumer/app/Main.hs | Independently composed minimal JSON and nine expected targets |
| scripts/probes.sh | Local compile-only constructor, type and import probes with artificial inputs |
| GUIDE.md | Empty positions example and expected offline result |

There are no fixture files outside these enclosing sources. The following
SHA-256 inventory also covers code, verification scripts, notices and
package metadata. Hpack generates the Cabal files and Stack the lock.
The ledger excludes itself and the checkout-only ignore file and CI workflow. Review
changed bytes and record origin and rights before refreshing any entry.
Run sha256sum on each listed path from the source root and use
python3 scripts/inventory.py to verify exact membership and hashes.

```
bb921857b572e37446070fdd1d0a4f236f52cbc144b52ae4f738489ec72a19e1  CHANGELOG.md
c936ada95476b37d6b9905212b8a6726308184449f3f42bf031e044e48740d69  GUIDE.md
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  LICENSE
7f2936c62352c46d62f5ccec9ae0de75175f6cbfcba5d89fd5fe81f792075a99  README.md
08b8e5fa7896e60583adccd2cf1c386c979312df2c3175e401ae2721086f855b  alpaca-trading-api.cabal
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
d52df56cbc2c465a85dff9f22b1093108bc7f881fa4f66e6fd7cfaff843fc0a9  package.yaml
02156832ad92795b88bb59eb6a1db82fb5f537b308f3ceb0a7d57e29bc2a5383  scripts/documentation.py
7d863fe854e6b1134474523810e0b9db11f494c5aceee8279e885627b96b7015  scripts/install.sh
d9f81de5414b9d6fd45d8565e95121dc9b4c5d61a3addea4b1d4af732baae079  scripts/inventory.py
f9a65f95b625a58cb2c772c93cf8ebc8ed92b2e8da0d3f70eec230df72479a8f  scripts/probes.sh
26bf31ea9a002bdcbb21dfea00e4f3de5a63ba53b502d7f0a1571568d41a859d  scripts/verify.sh
4d8debf92d7b7d06f7b15132dbf87d3ea849c2323487d880c5669bb6f9ccb3c2  src/Alpaca/Trading/Account.hs
3484d0e819b92ddd7b323025730ca9bfdb372b930b1e7cf7da3b81066fb7662a  src/Alpaca/Trading/Assets.hs
8d9b4cc7e9d07faa0be3204f761217623c1be0011da28ea445a830ee582829f9  src/Alpaca/Trading/Clock.hs
e7a7559e4ce1df56d7a5dbe8e0b3a712f8d7bbe130e8ca423f522f321a6aa0aa  src/Alpaca/Trading/Decimal.hs
40ed844dc9121c518d49840254b307a305edbebdc7f3a38770d3376a44c69664  src/Alpaca/Trading/Internal.hs
de8aa69f7271006c0d2d6a0aaaf6aca700f0562735e9ba72bbc1a28584965027  src/Alpaca/Trading/Orders.hs
2d5ac915bc225d8aacda3dbb3e77cd5bae3e972cfeba6f24dc88e8e31f74885f  src/Alpaca/Trading/Positions.hs
3be97349f85b14344badee74a337c215a31fd18ec47818ee8d27beef9768f243  src/Alpaca/Trading/Read.hs
35265f76274352cebc48effb852aee60d1ceee2878a5b0ec5945f50b75d6c3eb  src/Alpaca/Trading/Wire.hs
a9a1668cb5a553b20f97cbc14a654ae7015d2ea36feaac7a3edf528f11dcebf0  stack.yaml
406cfa57ffb3de7602256148e5105bd78ab13304a8de11e6b8c91f67c26b7a18  stack.yaml.lock
055ee31295ae115bb2556584a28d1c427617d428d48443be1e10a243c3053e6c  test/Main.hs
4f0c35fc81df933c0d5f62b85d01c788851c48346bfef78b7e05958987c4aafe  test/Requests.hs
```
