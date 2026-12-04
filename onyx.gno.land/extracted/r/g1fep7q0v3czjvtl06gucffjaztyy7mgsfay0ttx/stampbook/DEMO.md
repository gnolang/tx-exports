# Stampbook demo script (~2 minutes)

Setup before recording: realm deployed on Onyx, two Adena accounts ready
(merchant + customer) with test GNOT, terminal with
`scripts/generate_codes.py`, realm page open on gnoweb.

| Time | Shot | Narration / on-screen text |
| --- | --- | --- |
| 0:00 | Realm index page on gnoweb | "Paper stamp cards get lost and forged. Stampbook puts the card on Gno.land." |
| 0:15 | Merchant calls `CreateProgram("Siomay AA", "1 free portion", 3, 3, 365, 30)` via gnoweb Actions + Adena | "A food stall creates a program: collect 3 stamps, get a free portion." |
| 0:35 | Terminal: `python3 scripts/generate_codes.py 1 3` | "Codes are generated locally. Only hashes go on-chain — secrets stay private." |
| 0:50 | Merchant calls `RegisterCodes(1, <hashesCSV>, 90)` | "The merchant registers the hash batch." |
| 1:05 | Switch to customer account; `ClaimStamp(1, <secret1>)`, then secret2; show `customer/<addr>` page at 2/3 | "Each purchase, the customer claims one stamp. Progress is public and tamper-evident." |
| 1:25 | `ClaimStamp(1, <secret3>)`; show voucher page: active | "Third stamp — a voucher is issued automatically." |
| 1:40 | Merchant calls `RedeemVoucher(<id>)`; voucher page now redeemed | "The merchant redeems it once, at the stall." |
| 1:50 | Customer replays secret3 → rejected; merchant redeems again → rejected | "Replay and double-redeem are rejected by the realm." |
| 2:00 | Index page with program stats | "No token, no custody — just stamps that cannot be forged. Stampbook." |

Notes: use threshold 3 for the demo (real programs would use e.g. 9).
Pre-generate codes so no secret list lingers on screen longer than needed;
demo secrets are worthless after recording.
