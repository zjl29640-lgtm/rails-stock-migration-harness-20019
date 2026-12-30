# Depot monolith starting workspace

Rails style monolith for a harbour spare parts depot. The orders
controller owns pricing, stock decrement, and status changes; the
discount rule is copied into the HTML helper and the JSON
serializer; order status is a bare integer code; reservation
creation ignores idempotency keys; cancelling twice releases
stock twice; and the named status migration reports empty
counts.

The surrounding catalog, receiving, cycle counting, reorder,
shipment, returns, audit, outbox, and reporting modules are live
behaviour wired through `app/application.rb` and served by
`bin/server.rb` through Puma and Rack. Postgres access goes
through the pg driver in `app/infrastructure/postgres_gateway.rb`
and caching through the redis driver in
`app/infrastructure/redis_cache.rb`; both are pinned in
`Gemfile` and `Gemfile.lock`.

Run the seed check from the package root with
`ruby workspace/db/seeds.rb`. The task brief in
`../instruction.md` describes the refactor and migration
contract.
