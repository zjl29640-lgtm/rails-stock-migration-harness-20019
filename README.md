# rails-stock-migration-harness

A complete refactor and migration task for a Rails style depot
stock reservation monolith, packaged for offline evaluation with
a live Postgres, Redis, and HTTP stack under docker compose.

Layout: `instruction.md` is the candidate brief, `workspace/` is
the starting monolith with integer status codes and duplicated
pricing, `fixtures/legacy_orders.json` is the deterministic
synthetic seed, `db/init/001_schema.sql` is the Postgres schema,
`solution/` holds the reference patch and a second correct
implementation, `tests/` is the behaviour suite, `verifier/` is
the independent verifier, `milestones/` and `checkpoints/` hold
the staged checkpoints, and `eval_logs/` holds the recorded runs
and audit scripts.

The stack is Ruby 3.3.6 with pg 1.5.9, redis 5.3.0, puma 6.5.0,
rack 3.1.16, and rack-test 2.2.0, pinned with every transitive
gem in `workspace/Gemfile.lock`. Compose runs db
(postgres:16.4-alpine), cache (redis:7.2-alpine), api, solve,
and verify on an internal network. The Dockerfile installs the
drivers from the lockfile and copies only the workspace,
fixtures, schema, and package documents.

Reproduce every check from a clean checkout:

```bash
bash eval_logs/run_verify.sh
sha256sum -c SHA256SUMS
docker compose build
docker compose run --rm verify
```

The unmodified workspace fails the suite, the reference and
alternative implementations pass, and each negative control is
rejected for its named reason. See `LICENSING.md` and
`spdx_inventory.json` for the dependency inventory and the
training and evaluation grant.
