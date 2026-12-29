# Refactor and migrate the depot stock reservation monolith

You inherit a Rails style monolith for a harbour spare parts depot in
`workspace/`. It works, but every rule lives in the wrong place and a
status migration is overdue. Refactor it without changing what
customers and partner systems observe, except where this brief says
so explicitly.

## Starting state

OrdersController computes prices, decrements stock through a
callback style helper, and flips integer status codes. The discount
and tax rule is copied into OrdersHelper and OrderSerializer. Order
status is a bare integer: 0, 1, 2, 3, plus one legacy row carrying
code 9 that nobody can explain. Reservation creation accepts an
idempotency key and ignores it, so a retried request decrements
stock again. Cancelling a reservation releases its stock every time
it is called. One stored order total disagrees with the pricing
rule. The migration in
`workspace/db/migrate/20260101000001_add_named_status_to_orders.rb`
is a stub.

## Required outcome

1. Extract `PricingPolicy` as the single owner of the money rule,
   in integer cents: line subtotal is quantity times unit price;
   discount is 10 percent at or above 100000 cents subtotal, 5
   percent at or above 50000, otherwise zero, floored to whole
   cents; tax is 8 percent of the discounted amount, rounded half
   up to whole cents. Controller, helper, and serializer all read
   the policy result. Totals for existing orders do not change.
2. Extract `ReservationService` as the single owner of stock
   movement. Creating a reservation allocates lots earliest expiry
   first, decrements lot quantities and on hand counts exactly
   once, and runs inside the store transaction so an insufficient
   stock failure leaves every table untouched. Replaying the same
   idempotency key returns the original reservation and moves no
   stock. Cancelling releases stock only on the first cancel;
   later cancels return the cancelled reservation unchanged.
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
4. Keep the public contract stable. Routes do not change. The JSON
   response keeps `id`, `status_code`, `total_cents`, `currency`,
   and `lines` with `sku`, `quantity`, and `unit_price_cents`, and
   gains a `status` field carrying the named state. The HTML view
   shows the named status and the same formatted total as JSON.
   Reservation creation returns the reservation id, order id, named
   status, and total in cents.

## Acceptance

The verifier in `verifier/verify.rb` boots the workspace on the
deterministic fixture in `fixtures/legacy_orders.json` and checks
pricing tiers and rounding, migration mapping, quarantine and
rollback, idempotent replay, atomic insufficient stock handling,
single release on cancel, lot allocation order, and the HTML and
JSON contract. It prints one line per check and exits 0 only when
every check passes. Behaviour is judged, not file layout, beyond
the two extracted classes named above.
