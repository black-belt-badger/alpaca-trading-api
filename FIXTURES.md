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
Run sha256sum on each listed path from the source root and use
python3 scripts/inventory.py to verify exact membership and hashes.

The post-release cursor regression adds an invented invalid time bound.

```
afc2cf9283e0b42af2d7942852fbd283bda8ff8d69c8b69a87d8342d337c4336  CHANGELOG.md
3753afc8c4848c1befc492f9953593bda6febefb1a0224c1194c08802a0825e1  GUIDE.md
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  LICENSE
5dc086d3c32b6349d23d21580e28741dbb583c7b43a968fc3f4c6fbb39663d57  README.md
bc88b608096b0f737f9f2037becc5315ee039edfc6243f30d248f367232aceb1  alpaca-trading-api.cabal
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
720e5f1628e87c17753f8fdb7ef21a229ef0e747456cadf08f8b948f0d83f3e4  package.yaml
70efa9da0a3ede34b9170a7b5bc363b37686cd98fc31211c73610dfdf4312385  scripts/documentation.py
7d863fe854e6b1134474523810e0b9db11f494c5aceee8279e885627b96b7015  scripts/install.sh
d9f81de5414b9d6fd45d8565e95121dc9b4c5d61a3addea4b1d4af732baae079  scripts/inventory.py
f9a65f95b625a58cb2c772c93cf8ebc8ed92b2e8da0d3f70eec230df72479a8f  scripts/probes.sh
26bf31ea9a002bdcbb21dfea00e4f3de5a63ba53b502d7f0a1571568d41a859d  scripts/verify.sh
4d8debf92d7b7d06f7b15132dbf87d3ea849c2323487d880c5669bb6f9ccb3c2  src/Alpaca/Trading/Account.hs
3484d0e819b92ddd7b323025730ca9bfdb372b930b1e7cf7da3b81066fb7662a  src/Alpaca/Trading/Assets.hs
8d9b4cc7e9d07faa0be3204f761217623c1be0011da28ea445a830ee582829f9  src/Alpaca/Trading/Clock.hs
e7a7559e4ce1df56d7a5dbe8e0b3a712f8d7bbe130e8ca423f522f321a6aa0aa  src/Alpaca/Trading/Decimal.hs
40ed844dc9121c518d49840254b307a305edbebdc7f3a38770d3376a44c69664  src/Alpaca/Trading/Internal.hs
f161a951013f7c3b4d3eb80f31b75be2cb383880bcd642a861fa355f6017e8d5  src/Alpaca/Trading/OrderLifecycle.hs
a1494d0de7bcb29d857c19d59a38ac5debfe4b7b804547e176f3937746bb11a7  src/Alpaca/Trading/Orders.hs
2d5ac915bc225d8aacda3dbb3e77cd5bae3e972cfeba6f24dc88e8e31f74885f  src/Alpaca/Trading/Positions.hs
a6e36885263e68663855fbabea9357afd8b6f30a4e709b2d92e3ff6079339c45  src/Alpaca/Trading/Read.hs
287d7415f482ea33a0917468dc88d652babc32911c713faa8d15efd639063ff3  src/Alpaca/Trading/StrictJSON.hs
a30ff06a772519b342a112254eee82812e33b7ebc4c86ba87826c77d6ffdac23  src/Alpaca/Trading/TradeUpdates.hs
35265f76274352cebc48effb852aee60d1ceee2878a5b0ec5945f50b75d6c3eb  src/Alpaca/Trading/Wire.hs
a9a1668cb5a553b20f97cbc14a654ae7015d2ea36feaac7a3edf528f11dcebf0  stack.yaml
406cfa57ffb3de7602256148e5105bd78ab13304a8de11e6b8c91f67c26b7a18  stack.yaml.lock
ad5446c89cb5058af282972e25d31a54a1d86bcbeba3243bdcf5549f317145ce  test-lifecycle/Fixtures.hs
7ff93b5ddb55568f9e3497bd8cf853be651b6878a75bb0acf4afefa76b02f9b4  test-lifecycle/Journal.hs
0baf0ec299261e5d1c49754c7486808cebd482f4fa18c8801ec3bb0de2ff8eb4  test-lifecycle/Ledger.hs
f97947ab777a28d5014d26adf3537a1a6ab5903157e7743b3981112a6023609b  test-lifecycle/Lifecycle.hs
7c16e01f510fd5cae6bde56124f7580c4e1d8e888520cd3c5ad7b7764984b5ae  test-lifecycle/Main.hs
7aa4ef9c6a1384ab794b96b0fea1982aca448f0495c7b8eaaea4bc6e1eafea16  test-lifecycle/Peer.hs
23809656738b66d23c1b1b8deb478be8519e9a0edb5f9dd74a85334af2412fb6  test/Main.hs
5772ded4183e72690401ba48e1b1f8b143ba92245101c4b97f9ac51044ac8904  test/Requests.hs
cd0b210e94b36fbcf3be1824f648e3d934b7da514b2dafda428d74080fa6e602  test/TradeUpdates.hs
```
