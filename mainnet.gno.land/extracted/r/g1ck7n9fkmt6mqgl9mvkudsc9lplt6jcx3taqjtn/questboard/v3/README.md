# Questboard

A bounty board on Gno.land that tells people when it is their turn. Live on onyx-1 at `gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/questboard/v3`: [gnoweb](https://onyx.testnets.gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/questboard/v3), [source](https://onyx.testnets.gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/questboard/v3$source).

- `Post(title)` with `-send 2000000ugnot`: the GNOT sent is the reward, held by the realm.
- `Claim(id)`: the poster gets a Crier `action` notice whose Open button is the Approve form with `id` and `hunter` filled in.
- `Approve(id, hunter)`: pays the hunter and sends them a `payment` notice. `Reject(id, hunter)` reopens the quest and sends an `info` notice. `Cancel(id)` refunds an unclaimed quest.
- Each change also emits `QuestPosted`, `QuestClaimed`, `QuestPaid`, `QuestRejected` or `QuestCancelled` with `poster` and `hunter` addresses, so indexer feeds see it without Crier.

The whole Crier integration is one import and one call per state change:

```go
import crier "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v3"

crier.Notify(cross(cur), q.Poster, "action", hunterName+` claimed "`+q.Title+`". Approve to pay 2 GNOT`,
	"Quest #3. Reject to reopen it.", notice.ActionLink(selfPath(), "Approve", "id", "3", "hunter", hunter.String()))
```

Crier records the sender as `gno.land/r/.../questboard/v3` from the VM frame, and returns 0 instead of failing if the poster muted the board.

## Why Approve takes the hunter

A notice stays in the inbox until its reader dismisses it. In v1, `Approve(id)` paid whoever held the claim at the time of the call. If the poster rejected hunter A, hunter B claimed, and the poster then opened A's old notice, that form paid B. In v2 each Claim notice names its hunter, and `Approve`/`Reject` panic with `quest is claimed by B, not A`. `TestStaleApproveLinkCannotPayNewHunter` covers it, and the same call was refused live on onyx-1.

## Numbers (onyx-1)

| Call | Gas |
|---|---|
| Deploy | 16.1M |
| `Post` | 4.0M to 4.4M |
| `Claim` (1 notice) | 18.6M to 19.6M |
| `Approve` / `Reject` (1 notice) | 19.7M / 18.7M |

A notice costs more gas as the recipient's inbox grows: the same `Claim` measured 13.6M to 16.3M on v1, when the inboxes held fewer notices.

After the seed run, `Escrow()` is 2500000 and the realm address `g1palrhsguwp9xfxrz75r2urv5gp257xdthnj7w8` holds 2500000ugnot. `TestEscrowConservation` checks that invariant after every kind of state change.

## Limits

The poster decides. A hunter who did the work can be rejected, and the poster can then cancel and take the reward back. There is no arbiter.

Tests: `gno test ./r/questboard` from `gno/` (happy path, wrong caller, double claim, input checks, escrow conservation, stale approve link, render).
