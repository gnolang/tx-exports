# DoraHacks submission draft — TabKeeper

Title: TabKeeper — split the tavern bill, on-chain

One-liner: A Gno realm that escrows equal shares of a group bill and
pays the host only when the tab is full; cancel and everyone is refunded.

Description: Splitting a bill runs on trust and chasing people.
TabKeeper puts the chase in a realm: the host opens a tab for a fixed
total split into equal shares, guests pay exactly one share each in
ugnot, the realm holds the coins, and the host is paid the full total
atomically when the last share lands. Wrong amounts and double
payments are rejected; cancelling an unfilled tab refunds every payer.
Render lists tabs with live status on gnoweb. 4 tests cover settle,
refund, share math and rendering; lint is clean.

Links:
- Deployment (Onyx): https://onyx.testnets.gno.land/r/g1s6nwc6tra25h0r3gd75gxs9d8l096cchl8z4ga/tabkeeper
- Repo: <public repo URL after push>
- Demo video: <video URL after upload>

Rubric mapping: Technical 40% — real escrow coin movement, OriginSend
exact-share checks, user-call-only guard, tests. User appeal 20% —
one-call open/pay, readable gnoweb board. Creativity 20% — tavern tab
as a payments primitive. Docs/demo 20% — README with deploy + call
commands, demo video under 3 minutes.
