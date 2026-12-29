# Depot monolith starting workspace

Legacy Rails style monolith for a harbour spare parts depot. The
orders controller owns pricing, stock decrement, and status changes;
the discount rule is copied into the HTML helper and the JSON
serializer; order status is a bare integer code; reservation creation
ignores idempotency keys; cancelling twice releases stock twice; and
the named status migration is an unimplemented stub.

Run the seed check from the package root with
`ruby workspace/db/seeds.rb`. The candidate brief in
`../instruction.md` describes the refactor and migration contract.
