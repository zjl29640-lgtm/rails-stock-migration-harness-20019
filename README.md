# rails-stock-migration-harness

A complete refactor and migration task for a Rails style depot
stock reservation monolith, packaged for offline evaluation with
a live Postgres, Redis, and HTTP stack under docker compose.

Layout: `instruction.md` is the candidate brief, `workspace/` is
the starting monolith with integer status codes and duplicated
pricing, `src/` is the Python depot operations package (live
probe, stock snapshot sync, reservation audit, cache warmup, and
health aggregation over pg8000 and redis), `fixtures/legacy_orders.json` is the deterministic
synthetic seed, `db/init/001_schema.sql` is the Postgres schema,
`solution/` holds the reference patch and a second correct
implementation, `tests/` is the behaviour suite, `verifier/` is
the independent verifier, `milestones/` and `checkpoints/` hold
the staged checkpoints, and `eval_logs/` holds the recorded runs
and audit scripts.

The stack is Ruby 3.3.6 with pg 1.5.9, redis 5.3.0, puma 6.5.0,
rack 3.1.16, and rack-test 2.2.0, pinned with every transitive
gem in `workspace/Gemfile.lock`. The operations package runs on
Python 3 with pg8000 1.31.2 and redis 5.2.1, pinned with every
transitive package in `requirements.lock` and installed by pip in
the Dockerfile, which imports both drivers at build time. Compose runs db
(postgres:16.4-alpine), cache (redis:7.2-alpine), api, solve,
and verify on an internal network. The Dockerfile installs the
drivers from both lockfiles and copies only the workspace, the
operations package, fixtures, schema, and package documents. The
verify service runs the Ruby suite, the Python unit suite, and
the live probe, snapshot, audit, warmup, and health commands
across the container boundary.

Reproduce every check from a clean checkout:

```bash
bash eval_logs/run_verify.sh
python3 -B -m unittest tests.test_depot_ops
sha256sum -c SHA256SUMS
docker compose build
docker compose run --rm verify
```

The unmodified workspace fails the suite, the reference and
alternative implementations pass, and each negative control is
rejected for its named reason. See `LICENSING.md` and
`spdx_inventory.json` for the dependency inventory and the
training and evaluation grant.
