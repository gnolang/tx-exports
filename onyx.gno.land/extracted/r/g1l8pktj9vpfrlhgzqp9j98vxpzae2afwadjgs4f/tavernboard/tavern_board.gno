// Package tavernboard is the Tavern Board: an on-chain bounty board with
// escrow for Gno.land (Gnome Tavern Hackathon, Dec 2026).
//
// Anyone can post a quest (title, description, reward, deadline) and the
// reward is locked in escrow in this realm at posting time. Someone else
// claims the quest, submits proof (a URL), and the poster approves the
// proof — only then does the escrow pay out to the claimer. The poster
// can cancel (full refund) while the quest is still open.
//
// Written from scratch from docs.gno.land + the Day-1 escrow spike
// (~/workspace/gnome-tavern/spike/escrowspike.gno, our own code):
//   - Effective Gno, "Verifying inbound Coin payments": IsUserCall() +
//     unsafe.OriginSend() must be checked as a pair.
//   - Effective Gno, "Choosing between Coins and GRC20 tokens": the
//     banker (BankerTypeRealmSend) is the only way for a realm to send
//     coins; payment is push-only via -send.
//   - Spike finding: time.Now().Unix() is block time (deterministic),
//     and there is no on-chain scheduler, so expiry is LAZY — see
//     ExpireQuest. A panic reverts the whole transaction, so no function
//     ever panics after moving coins in the same call.
//
// Design decisions (hard think, see BUILD-REPORT.md):
//   - The reward is an explicit argument, matched against -send. The
//     implicit alternative (reward = whatever was sent) hides mistakes.
//   - A claim lasts 3 days (claimWindow). A lapsed claim returns the
//     quest to Open; it never refunds by itself.
//   - A quest whose deadline passed while Open is refunded to the
//     poster, but only by ExpireQuest or CancelQuest (terminal actions).
//     ClaimQuest on such a quest fails without moving coins.
//   - A Submitted quest never expires: the proof arrived in time, so
//     the poster may still approve after the deadline.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// denom is the native coin of the chain.
const denom = "ugnot"

// pkgPath is this realm's on-chain path. It is the fallback source of
// the realm address when init() did not run with a live cur (unit tests).
// Deployed on Onyx testnet 10 Dec 2026 as
// "gno.land/r/g1l8pktj9vpfrlhgzqp9j98vxpzae2afwadjgs4f/tavernboard".
const pkgPath = "gno.land/r/g1l8pktj9vpfrlhgzqp9j98vxpzae2afwadjgs4f/tavernboard"

// Quest statuses. Lifecycle: Open -> Claimed -> Submitted -> Completed.
// Cancelled is terminal (refund). A lapsed claim returns to Open.
const (
	statusOpen      = "Open"
	statusClaimed   = "Claimed"
	statusSubmitted = "Submitted"
	statusCompleted = "Completed"
	statusCancelled = "Cancelled"
)

// claimWindow is how long a claim lasts, in seconds (3 days). After it
// lapses without proof, the quest returns to Open.
const claimWindow int64 = 3 * 24 * 60 * 60

var (
	// realmAddr is this realm's own on-chain address, captured in init.
	realmAddr address
	// quests maps quest id -> Quest. Never deleted; ids only grow.
	quests map[int]Quest
	// nextID is the id the next posted quest receives.
	nextID int
)

func init(cur realm) {
	realmAddr = cur.Address()
	ensureState()
}

// ensureState allocates the quest map when init did not run (unit tests).
func ensureState() {
	if quests == nil {
		quests = make(map[int]Quest)
	}
}

// self returns this realm's own address, falling back to the address
// derived from the package path when init did not capture it.
func self() address {
	if realmAddr != "" {
		return realmAddr
	}
	return chain.PackageAddress(pkgPath)
}

// Quest is one bounty on the board.
type Quest struct {
	Poster        address
	Claimer       address
	Title         string
	Description   string
	Reward        int64
	Deadline      int64
	ClaimDeadline int64
	Status        string
	ProofURL      string
}

// RealmAddress returns this realm's own address.
func RealmAddress() address {
	return self()
}

// RealmBalance returns the ugnot currently held in escrow by this realm.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(self(), denom)
}

// Now returns the current block time as unix seconds.
func Now() int64 {
	return time.Now().Unix()
}

// QuestCount returns the number of quests ever posted.
func QuestCount() int {
	return nextID
}

// callerOf returns the direct EOA caller of a crossing function, and
// panics when the call does not come directly from a user. This blocks
// intermediate realms and `maketx run` scripts from faking the caller.
func callerOf(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("tavernboard: requires a direct user call")
	}
	return cur.Previous().Address()
}

// payOut sends `amount` ugnot from this realm to `to`.
func payOut(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		self(), to, chain.Coins{chain.NewCoin(denom, amount)},
	)
}

// getQuest returns the quest with `id`, or panics when it does not exist.
func getQuest(id int) Quest {
	ensureState()
	q, ok := quests[id]
	if !ok {
		panic("tavernboard: quest not found")
	}
	return q
}

// expireIfClaimLapsed returns the quest to Open when its claim window
// has lapsed. It never moves coins, so callers may safely continue (or
// fail) after it. It returns true when a claim was lapsed.
func expireIfClaimLapsed(id int) bool {
	q := quests[id]
	if q.Status != statusClaimed {
		return false
	}
	if time.Now().Unix() <= q.ClaimDeadline {
		return false
	}
	q.Claimer = ""
	q.ProofURL = ""
	q.ClaimDeadline = 0
	q.Status = statusOpen
	quests[id] = q
	return true
}

// PostQuest posts a new quest and locks `reward` ugnot in escrow. Call
// with -send, e.g. gnokey maketx call -send 1000000ugnot ... PostQuest
// "Title" "Description" 1000000 <deadline-unix>. The deadline must be a
// future unix timestamp. Returns the new quest id.
func PostQuest(cur realm, title string, description string, reward int64, deadline int64) int64 {
	caller := callerOf(cur)
	if title == "" {
		panic("tavernboard: title must not be empty")
	}
	if reward <= 0 {
		panic("tavernboard: reward must be positive")
	}
	if deadline <= time.Now().Unix() {
		panic("tavernboard: deadline must be in the future")
	}
	sent := unsafe.OriginSend().AmountOf(denom)
	if sent != reward {
		panic("tavernboard: sent amount does not match reward")
	}
	ensureState()
	id := nextID
	nextID++
	quests[id] = Quest{
		Poster:      caller,
		Title:       title,
		Description: description,
		Reward:      reward,
		Deadline:    deadline,
		Status:      statusOpen,
	}
	return int64(id)
}

// ClaimQuest claims an open quest. The claim lasts claimWindow (3 days);
// after that the quest returns to Open. Returns the new status.
func ClaimQuest(cur realm, id int) string {
	caller := callerOf(cur)
	q := getQuest(id)
	expireIfClaimLapsed(id)
	q = quests[id]
	if q.Status != statusOpen {
		panic("tavernboard: quest is not open")
	}
	if time.Now().Unix() > q.Deadline {
		panic("tavernboard: quest deadline passed; call ExpireQuest to refund the poster")
	}
	q.Claimer = caller
	q.ClaimDeadline = time.Now().Unix() + claimWindow
	q.Status = statusClaimed
	quests[id] = q
	return statusClaimed
}

// SubmitProof submits proof (a URL) for a quest claimed by the caller.
// Returns the new status.
func SubmitProof(cur realm, id int, proofURL string) string {
	caller := callerOf(cur)
	q := getQuest(id)
	expireIfClaimLapsed(id)
	q = quests[id]
	if q.Status != statusClaimed {
		panic("tavernboard: quest is not claimed")
	}
	if caller != q.Claimer {
		panic("tavernboard: only the claimer can submit proof")
	}
	if proofURL == "" {
		panic("tavernboard: proof URL must not be empty")
	}
	q.ProofURL = proofURL
	q.Status = statusSubmitted
	quests[id] = q
	return statusSubmitted
}

// ApproveProof approves the submitted proof and pays the escrowed
// reward to the claimer. Only the poster may call it, and only while
// the quest is Submitted. Approval is still allowed after the quest
// deadline, because the proof arrived in time. Returns the new status.
func ApproveProof(cur realm, id int) string {
	caller := callerOf(cur)
	q := getQuest(id)
	if q.Status != statusSubmitted {
		panic("tavernboard: quest has no submitted proof")
	}
	if caller != q.Poster {
		panic("tavernboard: only the poster can approve")
	}
	payOut(cur, q.Claimer, q.Reward)
	q.Status = statusCompleted
	quests[id] = q
	return statusCompleted
}

// RejectProof rejects the submitted proof and returns the quest to
// Claimed, so the claimer may submit new proof within the claim
// window. Only the poster may call it. Returns the new status.
func RejectProof(cur realm, id int) string {
	caller := callerOf(cur)
	q := getQuest(id)
	if q.Status != statusSubmitted {
		panic("tavernboard: quest has no submitted proof")
	}
	if caller != q.Poster {
		panic("tavernboard: only the poster can reject")
	}
	q.ProofURL = ""
	q.Status = statusClaimed
	quests[id] = q
	return statusClaimed
}

// CancelQuest cancels an open quest and refunds the full reward to the
// poster. Only the poster may call it, and only while the quest is
// Open. A lapsed claim is expired first, so a poster can cancel a
// quest whose claimer went silent. Returns the new status.
func CancelQuest(cur realm, id int) string {
	caller := callerOf(cur)
	q := getQuest(id)
	expireIfClaimLapsed(id)
	q = quests[id]
	if q.Status != statusOpen {
		panic("tavernboard: only an open quest can be cancelled")
	}
	if caller != q.Poster {
		panic("tavernboard: only the poster can cancel")
	}
	payOut(cur, q.Poster, q.Reward)
	q.Status = statusCancelled
	quests[id] = q
	return statusCancelled
}

// ExpireQuest enforces expiry lazily; anyone may call it. There is no
// on-chain scheduler, so an expired quest stays visible until someone
// triggers this (or ClaimQuest / CancelQuest / SubmitProof, which check
// the claim window first). Rules:
//   - Claimed + claim window lapsed + deadline still ahead: back to Open.
//   - Open or Claimed + deadline passed: full refund to the poster,
//     status Cancelled.
//   - Submitted, Completed, Cancelled, or not yet expired: fails.
//
// Returns the new status.
func ExpireQuest(cur realm, id int) string {
	callerOf(cur)
	q := getQuest(id)
	now := time.Now().Unix()
	switch q.Status {
	case statusClaimed:
		if now > q.Deadline {
			payOut(cur, q.Poster, q.Reward)
			q.Status = statusCancelled
			q.Claimer = ""
			q.ProofURL = ""
			q.ClaimDeadline = 0
			quests[id] = q
			return statusCancelled
		}
		if now > q.ClaimDeadline {
			q.Status = statusOpen
			q.Claimer = ""
			q.ProofURL = ""
			q.ClaimDeadline = 0
			quests[id] = q
			return statusOpen
		}
		panic("tavernboard: nothing to expire")
	case statusOpen:
		if now > q.Deadline {
			payOut(cur, q.Poster, q.Reward)
			q.Status = statusCancelled
			quests[id] = q
			return statusCancelled
		}
		panic("tavernboard: nothing to expire")
	default:
		panic("tavernboard: nothing to expire")
	}
}

// GetQuest returns the quest with `id`.
func GetQuest(id int) Quest {
	return getQuest(id)
}

// ListQuests returns one line per quest, newest last, filtered by
// `status`. Pass "" or "All" for every quest. Format per line:
// "id | title | status | reward ugnot".
func ListQuests(status string) string {
	ensureState()
	out := ""
	for i := 0; i < nextID; i++ {
		q := quests[i]
		if status != "" && status != "All" && q.Status != status {
			continue
		}
		out += strconv.Itoa(i) + " | " + q.Title + " | " + q.Status +
			" | " + strconv.FormatInt(q.Reward, 10) + " ugnot\n"
	}
	if out == "" {
		return "(no quests)\n"
	}
	return out
}

// Render shows the bounty board as Markdown for gnoweb.
func Render(_ string) string {
	ensureState()
	out := "# Tavern Board\n\n"
	out += "A bounty board with escrow. Post a quest, lock the reward, " +
		"and pay only when the work is proven.\n\n"
	out += "Quests: " + strconv.Itoa(nextID) + " | " +
		"Escrow held: " + strconv.FormatInt(RealmBalance(), 10) + " ugnot\n\n"
	out += "## How it works\n\n"
	out += "1. `PostQuest(title, description, reward, deadline)` with " +
		"`-send <reward>ugnot` — the reward is locked in escrow.\n"
	out += "2. `ClaimQuest(id)` — the claim lasts 3 days.\n"
	out += "3. `SubmitProof(id, proofURL)` — the claimer shows the work.\n"
	out += "4. `ApproveProof(id)` — the poster releases the reward, or " +
		"`RejectProof(id)` to ask for better proof.\n"
	out += "5. `CancelQuest(id)` refunds an open quest. " +
		"`ExpireQuest(id)` settles anything whose time ran out.\n\n"
	out += "## Quests\n\n"
	out += "| ID | Title | Reward | Status | Poster | Claimer | Deadline (unix) | Proof |\n"
	out += "|----|-------|--------|--------|--------|---------|-----------------|-------|\n"
	for i := 0; i < nextID; i++ {
		q := quests[i]
		claimer := "-"
		if q.Claimer != "" {
			claimer = q.Claimer.String()
		}
		proof := "-"
		if q.ProofURL != "" {
			proof = q.ProofURL
		}
		out += "| " + strconv.Itoa(i) +
			" | " + q.Title +
			" | " + strconv.FormatInt(q.Reward, 10) + " ugnot" +
			" | " + q.Status +
			" | " + q.Poster.String() +
			" | " + claimer +
			" | " + strconv.FormatInt(q.Deadline, 10) +
			" | " + proof + " |\n"
	}
	return out
}
