# alpaca-trading-api

The Hackage 0.1.0.0 release provides nine read-only Trading operations.
On main, the pure `marketClocks` builder also supports the v3 multi-market clock with offline fixtures.
A builder binds an origin-form GET target to a response projection.
Supply final response bytes yourself. Nothing here contacts a service,
selects an origin, looks up credentials or submits an order.

Published on [Hackage][release] under the MIT license. The first commit
(`284958acaa863f670f8418464f0e07451dfa5fc2`) contains the files from the original
source archive. Its SHA-256 is `f6054a1aacb9462ffc9592e3572ef75ae5f41638ddaa69f787c36f5126f8de8e`.
The Git checkout also includes post-release maintenance and CI.

[release]: https://hackage.haskell.org/package/alpaca-trading-api-0.1.0.0

Read [GUIDE.md](GUIDE.md) for wire rules, projection limits and the independent
installed example. See [FIXTURES.md](FIXTURES.md) for the source inventory and
[CHANGELOG.md](CHANGELOG.md) for changes.

From the root of a clean source tree with the guide's cached prerequisites,
run this command for the offline build, tests, archive replay and consumer.

```sh
bash scripts/verify.sh
```

These checks use synthetic data and require no account.

The Demo maintainer verified all nine read operations against a paper account
on 29 December 2026. The Demo's default walkthrough uses synthetic data.
The companion Client supports only the paper host.

[Demo walkthrough on Hackage][walk]

[walk]: https://hackage.haskell.org/package/alpaca-trading-demo-0.1.0.0/docs/alpaca-trading-demo/Walkthrough.html

## License and scope

The MIT license in [LICENSE](LICENSE) covers original project code, documentation,
examples and synthetic tests. Keep the notice with copies. Dependencies,
tools and third-party assets retain their own terms. This independent
project is not affiliated with or endorsed by Alpaca. Names and protocol
identifiers describe interoperability. No trademark rights, data access
or account permissions are granted.

The unreleased [day limit buy contract](GUIDE.md#day-limit-buy-contract)
prepares JSON and checks replies offline. It has no transport.

The same pure lifecycle module checks [price changes and cancellations](GUIDE.md#price-replacement-and-cancellation)
using synthetic order evidence.
