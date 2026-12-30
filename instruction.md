# Refactor and migrate the depot stock reservation monolith

You inherit a Rails style monolith for a harbour spare parts depot
in `workspace/`. It works, but every rule lives in the wrong place
and a status migration is overdue. Refactor it without changing
what customers and partner systems observe, except where this
brief says so explicitly.

## Runtime stack

The monolith runs on Ruby 3.3.6 with the pg driver for Postgres,
the redis driver for the cache service, and Puma with Rack for
HTTP. Direct gems are pinned in `workspace/Gemfile` and every
direct and transitive gem is pinned in `workspace/Gemfile.lock`.
The Dockerfile installs build tools and the Postgres client
headers, runs `bundle install` from the lockfile, and copies only
the workspace, fixtures, schema, and package documents into the
image. The image also installs Python 3 with the operations
package in `src/`: pg8000 1.31.2 and redis 5.2.1 plus every
transitive pin in `requirements.lock` are installed with pip at
build time, and the build imports `pg8000.dbapi` and `redis` to
prove the drivers load.

`docker compose` starts five services on an internal network.
The db service runs postgres:16.4-alpine with the schema in
`db/init/001_schema.sql`. The cache service runs
redis:7.2-alpine. The api service serves the Rack application on
port 8080 inside the network and checks Postgres and Redis at
boot when REQUIRE_LIVE_INFRA is set. The solve service mounts
`workspace/` for editing. The verify service mounts `workspace/`
read only plus the behaviour tests and verifier, then runs the
full suite across the container boundary against db, cache, and
api. Environment variables DATABASE_URL and REDIS_URL carry the
service addresses; ConfigLoader parses them and the gateways in
`workspace/app/infrastructure/` own the driver calls. The verify
service then runs the Python operations checks from `src/` across
the same network: the unit suite in `tests/test_depot_ops.py`, a
live probe over Postgres, Redis, and the api health route, a stock
snapshot sync from depot_parts into Redis with readback, a
reservation audit over the mirrored tables, a cache warmup, and a
health aggregation. With REQUIRE_LIVE_INFRA set, any failed probe
check fails verification.

## Starting state

OrdersController computes prices, decrements stock through a
callback style helper, and flips integer status codes. The
discount and tax rule is copied into OrdersHelper and
OrderSerializer. Order status is a bare integer: 0, 1, 2, 3,
plus one legacy row carrying code 9 that nobody can explain.
Reservation creation accepts an idempotency key and ignores it,
so a retried call decrements stock again. Cancelling a
reservation releases its stock every time it is called. One
stored order total disagrees with the pricing rule. The
migration in
`workspace/db/migrate/20260101000001_add_named_status_to_orders.rb`
reports empty counts and leaves rows unchanged.

Around that core, the catalog, lot inventory, supplier directory,
receiving, cycle counting, reorder planning, shipment planning,
returns, audit trail, notification outbox, import validation,
and reporting modules are live behaviour. Keep them working;
the daily board, stock board, and catalog endpoints depend on
them.

## Required outcome

1. Extract `PricingPolicy` as the single owner of the money rule,
   in integer cents: line subtotal is quantity times unit price;
   discount is 10 percent at or above 100000 cents subtotal, 5
   percent at or above 50000, otherwise zero, floored to whole
   cents; tax is 8 percent of the discounted amount, rounded half
   up to whole cents. Controller, helper, and serializer all read
   the policy result. Totals for existing orders do not change.
2. Extract `ReservationService` as the single owner of stock
   movement. Creating a reservation allocates lots earliest
   expiry first, decrements lot quantities and on hand counts
   exactly once, and runs inside the store transaction so an
   insufficient stock failure leaves every table untouched.
   Replaying the same idempotency key returns the original
   reservation and moves no stock. Cancelling releases stock
   only on the first cancel; later cancels return the cancelled
   reservation unchanged.
3. Replace bare integer status with named states: 0 pending,
   1 reserved, 2 fulfilled, 3 cancelled. Implement the migration
   `up` to backfill the named status for every mappable row,
   quarantine unmappable rows with status `quarantined` while
   preserving their original code, and report migrated count,
   quarantined order ids, and ids whose stored total disagrees
   with PricingPolicy, without silently rewriting stored totals.
   Implement `down` to restore integer codes from named states,
   keep quarantined rows on their original code, and preserve
   reservations created after `up` ran.
4. Keep the public contract stable. The four order routes do not
   change. The JSON response keeps `id`, `status_code`,
   `total_cents`, `currency`, and `lines` with `sku`, `quantity`,
   and `unit_price_cents`, and gains a `status` field carrying
   the named state. The HTML view shows the named status and the
   same formatted total as JSON. Reservation creation returns the
   reservation id, order id, named status, and total in cents.
5. Keep the live stack honest. The pg and redis drivers stay
   installed from the lockfile, the api service keeps answering
   `/health` with database and cache status, stock positions
   keep flowing through the Redis cache, and the working set
   keeps mirroring into the Postgres depot tables. The Python
   operations package keeps its pg8000 and redis drivers pinned
   in `requirements.lock`, and its probe, snapshot, audit,
   warmup, and health commands keep passing against the live
   db, cache, and api services.

## Acceptance

The behaviour suite in `tests/` and the verifier in
`verifier/verify.rb` boot the workspace on the deterministic
fixture in `fixtures/legacy_orders.json` and check pricing tiers
and rounding, migration mapping, quarantine and rollback,
idempotent replay, atomic insufficient stock handling, single
release on cancel, lot allocation order, the HTML and JSON
contract, the operations modules, package compliance, and, when
REQUIRE_LIVE_INFRA is set, the Postgres, Redis, and api services
across the compose network. Each check prints one line and the
process exits 0 only when every check passes. Behaviour is
judged, not file layout, beyond the two extracted classes named
above.

Local commands:

```bash
ruby tests/run_all.rb
ruby verifier/verify.rb
python3 -B -m unittest tests.test_depot_ops
python3 -B -m src.cli probe --json
docker compose build
docker compose run --rm verify
```
