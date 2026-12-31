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


```
099f013904c29273e3968ba5787b370d7b10e868656195e1a7f44282248710d8  .python-guard.jsonl
201deef749b9fd3f727dd0b0a8ba549b5ce513e2f52e1f994f1eb73264063364  CHANGELOG.md
0e87ded8f3be6e8af2263587703899e7511764454a51fd96e4771b6262562cb7  GUIDE.md
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  LICENSE
8ea32e9c5fd4c6c0b5415c7bcda7d3915975b5d40d1509aacc0b2a61b572a897  README.md
dbc39cb8094dc00341516f22e740ade61256e610189009344cffcef31064187c  alpaca-trading-api.cabal
f4cdd6f91a7c824d17f86df0009df2f1d31fb073404b8ae7c2939740c56daef8  examples/offline-consumer/LICENSE
05b671ca24664f35918536fd45f95eafe1e85dab82f4ff4d420ef8bb573c5e46  examples/offline-consumer/app/Main.hs
eea73f97aeab1853189fcaf68063bcfd0ffb2bf7fb431cb709adf48e22668ce5  examples/offline-consumer/offline-consumer.cabal
88e60dcccc2549ba4c871013624b3bc02c6044c13fca8686ca976e1a1799b0eb  examples/offline-consumer/package.yaml
32030bd728e2f287cd3017dc9424224924ed4c8f56635ae356fd5f84f0e7958a  package.yaml
d68b4eaea6d123e747eb4ebba8048ed1e376a587a697cf43691660b2bf8cf585  scripts/Documentation.hs
789e2a3843ac5291b7d5fec7aec9c071dc27d11cbbd96af8bbbc7d7d7c63a920  scripts/InstallPlan.hs
a530684a21b42679a4f9aec0fa0a27fa891838220cd2380b3c9d4ace4c7339c7  scripts/Inventory.hs
e7ea7abdad2d70783b213fc72f2d492ad9e5d448cb964b4a34102ddd67cd4a4d  scripts/check-python.sh
09782d9fca057e8adddebae15ca13304887caf9718d0277bdcaa6c3db57e80c6  scripts/check-source.sh
e698d20c059084e32813cd0086ea656c13e5f5c358d13d7f8031db2f804c0475  scripts/install.sh
f9a65f95b625a58cb2c772c93cf8ebc8ed92b2e8da0d3f70eec230df72479a8f  scripts/probes.sh
cd69e501f03e58cf17dc72be9957a27e08475bb451103fbc09397ef2c35b67c5  scripts/verify.sh
4d8debf92d7b7d06f7b15132dbf87d3ea849c2323487d880c5669bb6f9ccb3c2  src/Alpaca/Trading/Account.hs
3484d0e819b92ddd7b323025730ca9bfdb372b930b1e7cf7da3b81066fb7662a  src/Alpaca/Trading/Assets.hs
8d9b4cc7e9d07faa0be3204f761217623c1be0011da28ea445a830ee582829f9  src/Alpaca/Trading/Clock.hs
e7a7559e4ce1df56d7a5dbe8e0b3a712f8d7bbe130e8ca423f522f321a6aa0aa  src/Alpaca/Trading/Decimal.hs
40ed844dc9121c518d49840254b307a305edbebdc7f3a38770d3376a44c69664  src/Alpaca/Trading/Internal.hs
1b275f85381bb0218e44cf8efd86088e209137ec8c7e16b29aeae3c53b553b84  src/Alpaca/Trading/OrderLifecycle.hs
a1494d0de7bcb29d857c19d59a38ac5debfe4b7b804547e176f3937746bb11a7  src/Alpaca/Trading/Orders.hs
2d5ac915bc225d8aacda3dbb3e77cd5bae3e972cfeba6f24dc88e8e31f74885f  src/Alpaca/Trading/Positions.hs
a6e36885263e68663855fbabea9357afd8b6f30a4e709b2d92e3ff6079339c45  src/Alpaca/Trading/Read.hs
c7377b928df3e66eafb661f1f718554e0140d32487a9627a5062835110542691  src/Alpaca/Trading/StrictJSON.hs
ffba5b23723e7af5e606350226c0e7e1fd305abd1eadda4a6e139e9cfa53b6ee  src/Alpaca/Trading/TradeUpdates.hs
35265f76274352cebc48effb852aee60d1ceee2878a5b0ec5945f50b75d6c3eb  src/Alpaca/Trading/Wire.hs
2923019f5fe00eaa8231f1e044fca55996f6141e2bef69795d1e3b0d124ae037  stack-source-checks.yaml
745b780d264fb5058c06c543ba7a2a42490fc241afb36b8121efc55385b95ce9  stack-source-checks.yaml.lock
a9a1668cb5a553b20f97cbc14a654ae7015d2ea36feaac7a3edf528f11dcebf0  stack.yaml
406cfa57ffb3de7602256148e5105bd78ab13304a8de11e6b8c91f67c26b7a18  stack.yaml.lock
ad5446c89cb5058af282972e25d31a54a1d86bcbeba3243bdcf5549f317145ce  test-lifecycle/Fixtures.hs
7ff93b5ddb55568f9e3497bd8cf853be651b6878a75bb0acf4afefa76b02f9b4  test-lifecycle/Journal.hs
48545c27adc95633b211f054d7da04d97eff8ee1cdba691d0da9692817b5a4b4  test-lifecycle/Ledger.hs
9a49c1175c3abc147e1e4074c5c249d2bbc196b65a0556a8a4a16cecd8b5bf1d  test-lifecycle/Lifecycle.hs
1b408c0d80ee65c25da5ae67d1cb14b3d5c2f5f476341d5d49e6c1dce2677484  test-lifecycle/Main.hs
7aa4ef9c6a1384ab794b96b0fea1982aca448f0495c7b8eaaea4bc6e1eafea16  test-lifecycle/Peer.hs
e213a53cba5fda2a4c8153dedb2f1c681d3ccb3089cf361d110c5348c68719be  test/Changes.hs
052713ad57fd9116752a8d1643575b5c799ed0271aa2c24e2dde486dae019a0e  test/Main.hs
5772ded4183e72690401ba48e1b1f8b143ba92245101c4b97f9ac51044ac8904  test/Requests.hs
4101f4fcf383348f51cf9c9d664c8941211c8038abc419f56a432f70b4058c6d  test/Submission.hs
cd0b210e94b36fbcf3be1824f648e3d934b7da514b2dafda428d74080fa6e602  test/TradeUpdates.hs
```
