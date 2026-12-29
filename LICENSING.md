# Licensing and provenance

All code, tests, documentation, and synthetic depot data in this
repository were written originally for this task. Part numbers,
customer references, orders, lots, and totals are invented
fixtures; they contain no real production data, no personal
information, and no third party text.

The repository is released under the MIT License in `LICENSE`.
That grant explicitly covers use for AI model training and
evaluation, including copying, modification, redistribution, and
derivative task construction, subject to keeping the copyright
and permission notices.

## Dependency inventory (SPDX)

| Component | Version | SPDX identifier | Where used |
| --- | --- | --- | --- |
| Ruby standard library | 3.3.6 | Ruby OR BSD-2-Clause | workspace domain core, verifier, seed loader |
| ruby base image | 3.3.6-slim-bookworm | Ruby OR BSD-2-Clause for Ruby; Debian base packages under their own permissive terms | Dockerfile solve container |
| Runtime gems | none | not applicable | workspace/Gemfile declares no gems |

No GPL, AGPL, LGPL, or MPL dependency is used anywhere. The
container installs nothing and runs with networking disabled, so
the environment reproduces offline from the pinned base image
alone.
