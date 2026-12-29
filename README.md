# alpaca-trading-api

Haskell 0.1.0.0 candidate for nine read-only Trading operations.
A builder binds an origin-form GET target to a response projection.
Supply final response bytes yourself. Nothing here contacts a service,
selects an origin, looks up credentials or submits an order.

On Hackage, go to **Downloads** and choose **browse** next to the
source archive. All file paths below start at the package root.

Read `GUIDE.md` for wire rules, projection limits and the independent
installed example. See `FIXTURES.md` for the source inventory and
`CHANGELOG.md` for changes.

From the root of a clean source tree with the guide's cached prerequisites,
run this command for the offline build, tests, archive replay and consumer.

```sh
bash scripts/verify.sh
```

Success means synthetic evidence only. No account access, paper verification,
hosted CI, public package reservation or release approval is implied.

## License and scope

The MIT license in `LICENSE` covers original project code, documentation,
examples and synthetic tests. Keep the notice with copies. Dependencies,
tools and third-party assets retain their own terms. This independent
project is not affiliated with or endorsed by Alpaca. Names and protocol
identifiers describe interoperability. No trademark rights, data access
or account permissions are granted.
