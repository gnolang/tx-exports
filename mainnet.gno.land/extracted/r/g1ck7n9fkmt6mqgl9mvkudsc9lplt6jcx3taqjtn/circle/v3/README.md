# Circle

A rotating savings circle (an arisan) on Gno.land. Live on onyx-1 at `gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/circle/v3`: [gnoweb](https://onyx.testnets.gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/circle/v3), [Weekend circle](https://onyx.testnets.gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/circle/v3:c/1).

- `Create(name, contribution, members)`: 2 to 12 comma-separated g1 addresses in payout order, including you. Round 1 opens at once.
- `Contribute(id)` with exactly the contribution in ugnot. The last payment of a round sends the whole pot to that round's member and opens the next round.
- `Withdraw(id)` takes back your payment before the round completes, so a member who never pays can't trap anyone's GNOT.
- Events: `CircleCreated`, `Contributed`, `Withdrawn`, `PotPaid`, `CircleFinished`, each naming the addresses involved.

Crier does the reminding. When a round opens, every member gets an `action` notice whose button is the Contribute form with the id and amount filled in:

```go
crier.Notify(cross(cur), m, "action", "Round 2 of Tavern circle is due: 1 GNOT",
	"Round 1 paid 2 GNOT to @alice. This round's pot goes to @bob.",
	notice.ActionLink(selfPath(), "Contribute", "id", "1", ".send", "1000000ugnot"))
```

On payout the recipient also gets a `payment` notice.

## Notice budget

Crier keeps at most 20 unread notices per sender in one inbox and drops the rest. v1 sent every member an `info` notice on each payout plus an `action` notice for each round, 2 per round. In a 12-member circle where nobody dismisses, a member hit 20 at round 10, and the round 11 and 12 reminders and the last pot's `payment` notice were dropped.

v2 folds the payout news into the next round's reminder. A member gets one notice per round plus one when their pot pays: 13 at most for 12 members. `TestTwelveMembersStayUnderCrierCap` runs a full 12-member circle and checks every member ends with exactly 13 unread.

Members are stored in lower case. Bech32 also parses `G1...`, so v1 accepted the same account twice, and an upper-case slot could never be paid (`TestMemberAddressesAreCanonical`).

## Numbers (onyx-1)

| Call | Gas |
|---|---|
| Deploy | 18.8M |
| `Create`, 2 members (2 notices) | 29.3M to 31.1M |
| Plain `Contribute` | 3.6M to 3.9M |
| `Contribute` that pays a 2-member pot (3 notices) | 37.9M |

Whoever pays last in a round pays the gas and storage deposit for that round's notices: `len(members)+1` of them, about 0.024 GNOT of deposit each, which the readers get back when they dismiss.

After the seed run, `Held()` is 1000000 and the realm address `g17t8nkx4f8vv0frdtxy3rd6lvm9qa9wk7jjx549` holds 1000000ugnot.

## Limits

Circle has the same trust problem as an arisan on paper. The member paid in round 1 can stop paying afterwards and keep the pot. `Withdraw` returns the current round's money, but earlier rounds are gone. There is no collateral.

`Create` needs no consent from the other members, so anyone can list your address and send you reminders from this realm. Muting the realm in Crier stops them, and also stops reminders from circles you did join.

Tests: `gno test ./r/circle` from `gno/` (notices per member, input checks, wrong amount and caller, a full 3-round circle where the realm holds exactly `Held()` at every step, withdraw, a muted member not stalling payouts, 12-member notice budget, canonical addresses, render).
