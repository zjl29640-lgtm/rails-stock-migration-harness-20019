# rails-stock-migration-harness

A complete refactor and migration task for a Rails style depot
stock reservation monolith, packaged for offline evaluation.

Layout: `instruction.md` is the candidate brief, `workspace/` is
the starting monolith with integer status codes and duplicated
pricing, `fixtures/legacy_orders.json` is the deterministic
synthetic seed, `solution/` holds the reference patch and a second
correct implementation, `verifier/verify.rb` is the independent
behaviour verifier, and `eval_logs/` holds the recorded runs.

Reproduce every check from a clean checkout:

```bash
bash eval_logs/run_verify.sh
sha256sum -c SHA256SUMS
```

The unmodified workspace fails the verifier, the reference and
alternative implementations pass, and each negative control is
rejected for its named reason. The container builds from the
pinned `ruby:3.3.6-slim-bookworm` image with no network access and
no runtime gems; see `LICENSING.md` for the dependency inventory
and the training and evaluation grant.
