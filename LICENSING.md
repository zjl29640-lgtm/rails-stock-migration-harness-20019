# Licensing and provenance

All code, tests, documentation, and synthetic depot data in this
repository were written originally for this task. Part numbers,
customer references, orders, lots, suppliers, shipments, and
totals are invented fixtures; they contain no real production
data, no personal information, and no third party text.

The repository is released under the MIT License in `LICENSE`.
That grant explicitly covers use for AI model training and
evaluation, including copying, modification, redistribution, and
derivative task construction, subject to keeping the copyright
and permission notices.

## Dependency inventory (SPDX)

Direct gems are declared in `workspace/Gemfile`; the full direct
and transitive set is pinned in `workspace/Gemfile.lock` and
inventoried in `spdx_inventory.json`, which
`eval_logs/spdx_scan.py` regenerates and checks.

| Component | Version | SPDX identifier | Where used |
| --- | --- | --- | --- |
| pg | 1.5.9 | BSD-2-Clause | Postgres driver in the gateway |
| redis | 5.3.0 | MIT | Redis driver in the cache layer |
| redis-client | 0.32.0 | MIT | transitive, through redis |
| connection_pool | 3.0.3 | MIT | transitive, through redis-client |
| puma | 6.5.0 | BSD-3-Clause | HTTP server for the api service |
| nio4r | 2.8.1 | MIT OR BSD-2-Clause | transitive, through puma |
| rack | 3.1.16 | MIT | HTTP interface for the monolith |
| rack-test | 2.2.0 | MIT | HTTP contract checks |
| Ruby | 3.3.6 | Ruby OR BSD-2-Clause | language runtime and standard library |
| postgres image | 16.4-alpine | PostgreSQL | db service |
| redis image | 7.2-alpine | BSD-3-Clause | cache service |
| ruby base image | 3.3.6-slim-bookworm | Ruby OR BSD-2-Clause for Ruby; Debian base packages under their own permissive terms | Dockerfile |

No GPL, AGPL, or LGPL dependency is used anywhere in the direct
or transitive set. The compose network is internal, so the live
stack runs without outside access once the pinned images and
gems are present.
