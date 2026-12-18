package tavernescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1jsam9sv0pf5lmv87p2ysaluj3g8f6fpca804lh/tavernkit"
)

// Quest is a funded bounty locked in this realm until payout or refund.
type Quest struct {
	ID          int64
	Patron      address
	Builder     address
	Arbiter     address
	Title       string
	Description string
	ProofURL    string
	Bounty      int64
	Deadline    int64 // chain height; 0 = no deadline
	Status      string
	CreatedAt   int64
	UpdatedAt   int64
	RepAwarded  bool
}

var (
	quests       avl.Tree // idKey -> *Quest
	reputation   avl.Tree // builder address string -> int64 score
	nextQuestID  int64    = 1
	totalEscrowed int64
	totalPaid     int64
	totalRefunded int64
)

func assertUser(cur realm) address {
	// Prefer threaded previous-realm when it is an EOA; otherwise use the
	// transaction signer (needed for the gno test harness and gnokey MsgCall).
	prev := cur.Previous()
	if prev.PkgPath() == "" && prev.Address() != address("") {
		return prev.Address()
	}
	caller := unsafe.OriginCaller()
	if caller == address("") {
		panic("tavernescrow: missing caller")
	}
	return caller
}

func getQuest(id int64) *Quest {
	key := tavernkit.IdKey(id)
	if !quests.Has(key) {
		panic("tavernescrow: quest not found")
	}
	return quests.Get(key).(*Quest)
}

func touch(q *Quest) {
	q.UpdatedAt = runtime.ChainHeight()
}

func bumpRep(builder address, delta int64) {
	if builder == address("") || delta == 0 {
		return
	}
	key := builder.String()
	score := int64(0)
	if reputation.Has(key) {
		score = reputation.Get(key).(int64)
	}
	reputation.Set(key, score+delta)
}

// CreateQuest locks OriginSend ugnot as a bounty. Optional arbiter + deadline height.
func CreateQuest(cur realm, title string, description string, arbiter address, deadlineHeight int64) int64 {
	caller := assertUser(cur)
	if title == "" {
		panic("tavernescrow: title required")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if amount <= 0 {
		panic("tavernescrow: fund the quest with ugnot via -send")
	}
	if deadlineHeight < 0 {
		panic("tavernescrow: deadline must be >= 0")
	}

	id := nextQuestID
	nextQuestID++
	height := runtime.ChainHeight()
	q := &Quest{
		ID:          id,
		Patron:      caller,
		Arbiter:     arbiter,
		Title:       title,
		Description: description,
		Bounty:      amount,
		Deadline:    deadlineHeight,
		Status:      tavernkit.StatusOpen,
		CreatedAt:   height,
		UpdatedAt:   height,
	}
	quests.Set(tavernkit.IdKey(id), q)
	totalEscrowed += amount
	return id
}

// ClaimQuest lets a builder reserve an open quest.
func ClaimQuest(cur realm, id int64) {
	caller := assertUser(cur)
	q := getQuest(id)
	if q.Status != tavernkit.StatusOpen {
		panic("tavernescrow: quest is not open")
	}
	if caller == q.Patron {
		panic("tavernescrow: patron cannot claim their own quest")
	}
	if q.Deadline > 0 && runtime.ChainHeight() > q.Deadline {
		panic("tavernescrow: quest deadline passed")
	}
	q.Builder = caller
	q.Status = tavernkit.StatusClaimed
	touch(q)
}

// SubmitProof attaches a deliverable URL while claimed by the builder.
func SubmitProof(cur realm, id int64, proofURL string) {
	caller := assertUser(cur)
	q := getQuest(id)
	if q.Status != tavernkit.StatusClaimed && q.Status != tavernkit.StatusSubmitted {
		panic("tavernescrow: quest not in claimable proof state")
	}
	if caller != q.Builder {
		panic("tavernescrow: only the builder can submit proof")
	}
	if proofURL == "" {
		panic("tavernescrow: proof URL required")
	}
	q.ProofURL = proofURL
	q.Status = tavernkit.StatusSubmitted
	touch(q)
}

// ApprovePayout lets the patron release escrowed ugnot to the builder.
func ApprovePayout(cur realm, id int64) {
	caller := assertUser(cur)
	q := getQuest(id)
	if q.Status != tavernkit.StatusSubmitted && q.Status != tavernkit.StatusClaimed {
		panic("tavernescrow: quest not ready for payout")
	}
	if caller != q.Patron {
		panic("tavernescrow: only the patron can approve payout")
	}
	if q.Builder == address("") {
		panic("tavernescrow: no builder to pay")
	}
	payout(cur, q, q.Builder)
	q.Status = tavernkit.StatusPaid
	if !q.RepAwarded {
		bumpRep(q.Builder, 10)
		q.RepAwarded = true
	}
	totalPaid += q.Bounty
	touch(q)
}

// RefundPatron returns escrow after deadline if still open/claimed, or when patron cancels open quest.
func RefundPatron(cur realm, id int64) {
	caller := assertUser(cur)
	q := getQuest(id)
	height := runtime.ChainHeight()
	switch q.Status {
	case tavernkit.StatusOpen:
		if caller != q.Patron {
			panic("tavernescrow: only patron can cancel an open quest")
		}
	case tavernkit.StatusClaimed, tavernkit.StatusSubmitted:
		if q.Deadline == 0 || height <= q.Deadline {
			panic("tavernescrow: cannot refund before deadline")
		}
		if caller != q.Patron {
			panic("tavernescrow: only patron can refund after deadline")
		}
	default:
		panic("tavernescrow: quest not refundable")
	}
	payout(cur, q, q.Patron)
	q.Status = tavernkit.StatusRefunded
	totalRefunded += q.Bounty
	touch(q)
}

// Dispute marks a submitted quest for arbiter review.
func Dispute(cur realm, id int64) {
	caller := assertUser(cur)
	q := getQuest(id)
	if q.Status != tavernkit.StatusSubmitted && q.Status != tavernkit.StatusClaimed {
		panic("tavernescrow: quest not disputable")
	}
	if q.Arbiter == address("") {
		panic("tavernescrow: no arbiter configured")
	}
	if caller != q.Patron && caller != q.Builder {
		panic("tavernescrow: only patron or builder can dispute")
	}
	q.Status = tavernkit.StatusDisputed
	touch(q)
}

// ResolveDispute lets the arbiter pay builder (true) or refund patron (false).
func ResolveDispute(cur realm, id int64, payBuilder bool) {
	caller := assertUser(cur)
	q := getQuest(id)
	if q.Status != tavernkit.StatusDisputed {
		panic("tavernescrow: quest not disputed")
	}
	if caller != q.Arbiter {
		panic("tavernescrow: only arbiter can resolve")
	}
	if payBuilder {
		if q.Builder == address("") {
			panic("tavernescrow: no builder")
		}
		payout(cur, q, q.Builder)
		if !q.RepAwarded {
			bumpRep(q.Builder, 5)
			q.RepAwarded = true
		}
		totalPaid += q.Bounty
	} else {
		payout(cur, q, q.Patron)
		totalRefunded += q.Bounty
	}
	q.Status = tavernkit.StatusResolved
	touch(q)
}

func payout(cur realm, q *Quest, to address) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	have := bk.GetCoins(realmAddr).AmountOf("ugnot")
	amount := q.Bounty
	if amount > have {
		amount = have
	}
	if amount > 0 {
		bk.SendCoins(realmAddr, to, chain.Coins{chain.NewCoin("ugnot", amount)})
	}
}

// ReputationOf returns the on-chain guild score for a builder.
func ReputationOf(builder address) int64 {
	key := builder.String()
	if !reputation.Has(key) {
		return 0
	}
	return reputation.Get(key).(int64)
}

// QuestCount returns how many quests exist.
func QuestCount() int {
	return quests.Size()
}

// Render exposes a Markdown board for gnoweb.
func Render(path string) string {
	out := "# TavernEscrow — Guild Quest Board\n\n"
	out += "On-chain milestone bounties with real `ugnot` escrow, deadline refunds, "
	out += "arbiter disputes, and composable builder reputation.\n\n"
	out += "| Metric | Value |\n| --- | ---: |\n"
	out += "| Quests | " + strconv.Itoa(quests.Size()) + " |\n"
	out += "| Escrowed (lifetime) | " + tavernkit.FormatUgnot(totalEscrowed) + " |\n"
	out += "| Paid | " + tavernkit.FormatUgnot(totalPaid) + " |\n"
	out += "| Refunded | " + tavernkit.FormatUgnot(totalRefunded) + " |\n"
	out += "| Builders with reputation | " + strconv.Itoa(reputation.Size()) + " |\n\n"

	if path == "reputation" || path == "/reputation" {
		out += "## Builder reputation\n\n"
		if reputation.Size() == 0 {
			out += "_No reputation awarded yet._\n"
			return out
		}
		reputation.Iterate("", "", func(k string, v any) bool {
			out += "- `" + k + "`: **" + strconv.FormatInt(v.(int64), 10) + "**\n"
			return false
		})
		return out
	}

	out += "## Quests\n\n"
	if quests.Size() == 0 {
		out += "_No quests yet. Call `CreateQuest` with `-send <n>ugnot`._\n"
		return out
	}
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		out += "### #" + strconv.FormatInt(q.ID, 10) + " — " + q.Title + "\n"
		out += "- Status: **" + q.Status + "**\n"
		out += "- Bounty: " + tavernkit.FormatUgnot(q.Bounty) + "\n"
		out += "- Patron: `" + q.Patron.String() + "`\n"
		if q.Builder != address("") {
			out += "- Builder: `" + q.Builder.String() + "`\n"
		}
		if q.Arbiter != address("") {
			out += "- Arbiter: `" + q.Arbiter.String() + "`\n"
		}
		if q.Deadline > 0 {
			out += "- Deadline height: `" + strconv.FormatInt(q.Deadline, 10) + "`\n"
		}
		if q.ProofURL != "" {
			out += "- Proof: " + q.ProofURL + "\n"
		}
		if q.Description != "" {
			out += "\n" + q.Description + "\n"
		}
		out += "\n"
		return false
	})
	out += "\n[View reputation board](reputation)\n"
	return out
}
