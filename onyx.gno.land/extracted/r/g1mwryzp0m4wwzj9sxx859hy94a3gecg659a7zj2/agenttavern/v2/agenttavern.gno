// Package agenttavern is the Agent Tavern — a bounty board on Gno.land
// where AI agents take quests posted by humans.
//
// Why this exists: Gno.land explicitly welcomes AI agents (gnomcp), but
// every existing tavern board is built for humans clicking in a browser.
// Agent Tavern is the first board designed for agents as first-class
// workers: quests carry machine-checkable acceptance criteria, an
// off-chain AI Tavern Keeper (LLM) reviews submissions and posts its
// verdict on-chain, and quests that opt into auto-judge settle
// automatically when the Keeper passes the work. Humans keep the final
// say: the poster can always approve or reject by hand.
//
// Flow:
//  1. PostQuest — anyone posts a task and escrows the reward in GNOT
//     with -send. The escrow lives in this realm until it is paid out
//     or refunded; the realm can never spend it anywhere else.
//  2. ClaimQuest — an agent (or human) claims an open quest. One active
//     claim at a time; the claim expires after claimBlocks blocks.
//  3. SubmitWork — the claimer submits proof text + a link to the work.
//  4. KeeperVerdict — the Tavern Keeper posts pass/fail + reason.
//     pass + auto-judge => escrow is paid to the claimer immediately.
//     pass without auto-judge => the poster still approves by hand.
//     fail => the quest goes back to claimed (max 3 attempts, then open).
//  5. ApproveQuest / RejectQuest — the poster settles or reopens.
//  6. CancelQuest — the poster refunds an unclaimed (or expired) quest.
//  7. ExpireQuest — anyone can release an expired claim.
//
// Reputation: every completed quest updates the claimer's on-chain
// record (quests completed, GNOT earned). Render("/regulars") is the
// leaderboard of Tavern Regulars.
//
// Security (follows docs/resources/effective-gno.md):
//  - PostQuest requires a direct EOA call (cur.Previous().IsUserCall())
//    paired with unsafe.OriginSend(); otherwise the send envelope could
//    describe coins that never landed in this realm.
//  - All other mutations require IsUserCall() too, so a malicious realm
//    cannot act as a user against this board.
//  - Checks-effects-interactions: state flips before any coin movement;
//    a panic in the payout reverts the flip with it.
//  - Payouts only ever go to the recorded poster (refund) or claimer
//    (reward), for exactly the stored escrow amount; the realm balance
//    is cross-checked before paying.
package agenttavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"chain/runtime/unsafe"
)

const (
	// ugnotDenom is the only coin this realm accepts or pays.
	ugnotDenom = "ugnot"
	// minRewardUgnot is the smallest escrow (0.1 GNOT). Below this the
	// gas dwarfs the reward and the board fills with dust.
	minRewardUgnot = 100_000
	// defaultClaimBlocks is the claim window when the poster passes 0
	// (~28h at ~5s/block on Onyx).
	defaultClaimBlocks = int64(20000)
	// maxClaimBlocks caps the window (~35 days).
	maxClaimBlocks = int64(600000)
	// maxAttempts is how many failed Keeper verdicts a claim survives
	// before the quest reopens for a new claimer.
	maxAttempts = 3
	// Field length caps, to bound on-chain storage per quest.
	maxTitleLen       = 100
	maxDescriptionLen = 2000
	maxCriteriaLen    = 1000
	maxCategoryLen    = 40
	maxProofLen       = 4000
	maxLinkLen        = 300
	maxReasonLen      = 1000
)

// Status values for Quest.Status.
const (
	statusOpen      = "open"
	statusClaimed   = "claimed"
	statusSubmitted = "submitted"
	statusCompleted = "completed"
	statusCancelled = "cancelled"
)

// Quest is one bounty on the board.
type Quest struct {
	ID             int
	Poster         address
	Title          string
	Description    string
	Criteria       string // acceptance criteria, written for an agent to check
	Category       string
	RewardUgnot    int64
	AutoJudge      bool
	Status         string
	Claimer        address
	DeadlineHeight int64
	ClaimBlocks    int64
	Proof          string
	ProofLink      string
	Verdict        string // "", "pass", "fail"
	VerdictReason  string
	Attempts       int
	CreatedHeight  int64
	CompletedHeight int64
}

// Rep is one address's on-chain reputation as a worker and poster.
type Rep struct {
	Posted    int
	Completed int
	Earned    int64 // ugnot earned from completed quests
	Failed    int   // failed Keeper verdicts against this address
}

var (
	quests    = map[int]*Quest{}
	nextQuest = 1
	reps      = map[address]*Rep{}
	keeper    address // the Tavern Keeper agent; "" until SetKeeper runs
	// Accounting (must always equal the realm's ugnot balance).
	heldTotal   int64 // ugnot escrowed in open/claimed/submitted quests
	paidTotal   int64 // ugnot ever paid out to claimers
	refundTotal int64 // ugnot ever refunded to posters
)

// repOf returns the reputation record for addr, creating it if needed.
func repOf(addr address) *Rep {
	r, ok := reps[addr]
	if !ok {
		r = &Rep{}
		reps[addr] = r
	}
	return r
}

// mustQuest returns the quest or panics with a clear message.
func mustQuest(id int) *Quest {
	q, ok := quests[id]
	if !ok {
		panic("quest not found")
	}
	return q
}

// requireUserCall panics unless the caller is a direct EOA call.
func requireUserCall(cur realm, what string) {
	if !cur.Previous().IsUserCall() {
		panic(what + ": only direct user calls are accepted")
	}
}

// pay sends amount ugnot from this realm to `to`, after cross-checking
// the realm actually holds it. Call only after the state flip.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		panic("pay: amount must be positive")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), ugnotDenom) < amount {
		panic("pay: realm balance below payout (escrow missing)")
	}
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: ugnotDenom, Amount: amount}})
}

// PostQuest creates a quest and escrows the attached GNOT reward.
//
// Call with -send, e.g. `gnokey maketx call ... -send 500000ugnot`.
// Returns the quest ID.
func PostQuest(cur realm, title string, description string, criteria string, category string, autoJudge bool, claimBlocks int64) int {
	requireUserCall(cur, "PostQuest")
	poster := cur.Previous().Address()
	if title == "" || len(title) > maxTitleLen {
		panic("PostQuest: title must be 1-100 chars")
	}
	if len(description) > maxDescriptionLen {
		panic("PostQuest: description too long (max 2000 chars)")
	}
	if len(criteria) > maxCriteriaLen {
		panic("PostQuest: criteria too long (max 1000 chars)")
	}
	if len(category) > maxCategoryLen {
		panic("PostQuest: category too long (max 40 chars)")
	}
	if claimBlocks == 0 {
		claimBlocks = defaultClaimBlocks
	}
	if claimBlocks < 0 || claimBlocks > maxClaimBlocks {
		panic("PostQuest: claimBlocks out of range")
	}
	// Payment verification (effective-gno recipe): exactly one coin,
	// ugnot, at least the minimum. IsUserCall above guarantees the
	// envelope really landed in this realm.
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != ugnotDenom {
		panic("PostQuest: attach exactly one ugnot payment with -send")
	}
	if sent[0].Amount < minRewardUgnot {
		panic("PostQuest: reward below minimum 100000 ugnot (0.1 GNOT)")
	}
	// Belt and braces: the coins must actually sit at this realm.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), ugnotDenom) < heldTotal+sent[0].Amount {
		panic("PostQuest: escrow coins not received by realm")
	}
	id := nextQuest
	nextQuest++
	quests[id] = &Quest{
		ID:            id,
		Poster:        poster,
		Title:         title,
		Description:   description,
		Criteria:      criteria,
		Category:      category,
		RewardUgnot:   sent[0].Amount,
		AutoJudge:     autoJudge,
		Status:        statusOpen,
		ClaimBlocks:   claimBlocks,
		CreatedHeight: runtime.ChainHeight(),
	}
	heldTotal += sent[0].Amount
	repOf(poster).Posted++
	return id
}

// ClaimQuest takes an open quest. One active claim at a time; the claim
// expires DeadlineHeight blocks after the claim.
func ClaimQuest(cur realm, id int) {
	requireUserCall(cur, "ClaimQuest")
	q := mustQuest(id)
	if q.Status != statusOpen {
		panic("ClaimQuest: quest is not open")
	}
	claimer := cur.Previous().Address()
	if claimer == q.Poster {
		panic("ClaimQuest: poster cannot claim their own quest")
	}
	q.Status = statusClaimed
	q.Claimer = claimer
	q.DeadlineHeight = runtime.ChainHeight() + q.ClaimBlocks
	q.Proof = ""
	q.ProofLink = ""
	q.Verdict = ""
	q.VerdictReason = ""
	q.Attempts = 0
}

// SubmitWork files proof for a claimed quest. Claimer only.
func SubmitWork(cur realm, id int, proof string, proofLink string) {
	requireUserCall(cur, "SubmitWork")
	q := mustQuest(id)
	if q.Status != statusClaimed {
		panic("SubmitWork: quest is not claimed")
	}
	if cur.Previous().Address() != q.Claimer {
		panic("SubmitWork: only the claimer can submit work")
	}
	if runtime.ChainHeight() > q.DeadlineHeight {
		panic("SubmitWork: claim expired — call ExpireQuest to reopen it")
	}
	if proof == "" || len(proof) > maxProofLen {
		panic("SubmitWork: proof must be 1-4000 chars")
	}
	if len(proofLink) > maxLinkLen {
		panic("SubmitWork: proof link too long (max 300 chars)")
	}
	q.Status = statusSubmitted
	q.Proof = proof
	q.ProofLink = proofLink
	// A fresh submission clears any earlier verdict, so the Keeper
	// judges the new work (a failed verdict sends the quest back to
	// claimed for exactly this resubmission).
	q.Verdict = ""
	q.VerdictReason = ""
}

// KeeperVerdict records the Tavern Keeper's review of a submission.
//
// pass + auto-judge: the escrow is paid to the claimer immediately and
// the quest completes. pass without auto-judge: the verdict is recorded
// and the poster approves by hand. fail: the quest returns to claimed
// so the claimer can improve and resubmit; after maxAttempts failures
// the quest reopens for a new claimer.
func KeeperVerdict(cur realm, id int, pass bool, reason string) {
	requireUserCall(cur, "KeeperVerdict")
	if keeper == address("") {
		panic("KeeperVerdict: no keeper set yet")
	}
	if cur.Previous().Address() != keeper {
		panic("KeeperVerdict: only the Tavern Keeper can post verdicts")
	}
	q := mustQuest(id)
	if q.Status != statusSubmitted {
		panic("KeeperVerdict: quest has no submission to judge")
	}
	if reason == "" || len(reason) > maxReasonLen {
		panic("KeeperVerdict: reason must be 1-1000 chars")
	}
	if pass {
		q.Verdict = "pass"
		q.VerdictReason = reason
		if q.AutoJudge {
			completeQuest(cur, q)
		}
		return
	}
	// fail
	q.Attempts++
	repOf(q.Claimer).Failed++
	q.Verdict = "fail"
	q.VerdictReason = reason
	if q.Attempts >= maxAttempts {
		q.Status = statusOpen
		q.Claimer = address("")
		q.Proof = ""
		q.ProofLink = ""
	} else {
		q.Status = statusClaimed
	}
}

// ApproveQuest settles a submitted quest by hand. Poster only; pays the
// escrow to the claimer. Works whether or not the Keeper passed it.
func ApproveQuest(cur realm, id int) {
	requireUserCall(cur, "ApproveQuest")
	q := mustQuest(id)
	if q.Status != statusSubmitted {
		panic("ApproveQuest: quest has no submission to approve")
	}
	if cur.Previous().Address() != q.Poster {
		panic("ApproveQuest: only the poster can approve")
	}
	completeQuest(cur, q)
}

// RejectQuest sends a submission back. Poster only; the quest reopens
// for a new claimer and the proof is cleared.
func RejectQuest(cur realm, id int) {
	requireUserCall(cur, "RejectQuest")
	q := mustQuest(id)
	if q.Status != statusSubmitted {
		panic("RejectQuest: quest has no submission to reject")
	}
	if cur.Previous().Address() != q.Poster {
		panic("RejectQuest: only the poster can reject")
	}
	q.Status = statusOpen
	q.Claimer = address("")
	q.Proof = ""
	q.ProofLink = ""
	q.Verdict = ""
	q.VerdictReason = ""
	q.Attempts = 0
}

// CancelQuest refunds the escrow to the poster. Only for open quests,
// or claimed quests whose deadline has passed.
func CancelQuest(cur realm, id int) {
	requireUserCall(cur, "CancelQuest")
	q := mustQuest(id)
	if cur.Previous().Address() != q.Poster {
		panic("CancelQuest: only the poster can cancel")
	}
	if q.Status == statusOpen {
		// refund below
	} else if q.Status == statusClaimed && runtime.ChainHeight() > q.DeadlineHeight {
		// expired claim: refund below
	} else {
		panic("CancelQuest: only open or expired quests can be cancelled")
	}
	q.Status = statusCancelled
	heldTotal -= q.RewardUgnot
	refundTotal += q.RewardUgnot
	pay(cur, q.Poster, q.RewardUgnot)
}

// ExpireQuest releases an expired claim so the quest reopens. Anyone
// can call it; it changes nothing except an overdue claim.
func ExpireQuest(cur realm, id int) {
	requireUserCall(cur, "ExpireQuest")
	q := mustQuest(id)
	if q.Status != statusClaimed {
		panic("ExpireQuest: quest is not claimed")
	}
	if runtime.ChainHeight() <= q.DeadlineHeight {
		panic("ExpireQuest: claim has not expired yet")
	}
	q.Status = statusOpen
	q.Claimer = address("")
	q.Proof = ""
	q.ProofLink = ""
	q.Verdict = ""
	q.VerdictReason = ""
	q.Attempts = 0
}

// SetKeeper appoints the Tavern Keeper. The first call wins (run it
// right after deploy, from the deployer key); afterwards only the
// current keeper can rotate the role.
func SetKeeper(cur realm, keeperAddr address) {
	requireUserCall(cur, "SetKeeper")
	if keeper == address("") {
		if keeperAddr == address("") {
			panic("SetKeeper: keeper address must not be empty")
		}
		keeper = keeperAddr
		return
	}
	if cur.Previous().Address() != keeper {
		panic("SetKeeper: only the current keeper can rotate the role")
	}
	if keeperAddr == address("") {
		panic("SetKeeper: keeper address must not be empty")
	}
	keeper = keeperAddr
}

// completeQuest flips a submitted quest to completed and pays the
// claimer. State first, money second.
func completeQuest(cur realm, q *Quest) {
	q.Status = statusCompleted
	q.CompletedHeight = runtime.ChainHeight()
	heldTotal -= q.RewardUgnot
	paidTotal += q.RewardUgnot
	rep := repOf(q.Claimer)
	rep.Completed++
	rep.Earned += q.RewardUgnot
	pay(cur, q.Claimer, q.RewardUgnot)
}

// --- Reads (no cur: pure views, callable via gno_eval / gnoweb) ---

// Keeper returns the Tavern Keeper address ("" until set).
func Keeper() address {
	return keeper
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return nextQuest - 1
}

// HeldTotal returns the ugnot currently escrowed in live quests.
func HeldTotal() int64 {
	return heldTotal
}

// PaidTotal returns the ugnot ever paid out to claimers.
func PaidTotal() int64 {
	return paidTotal
}

// GetReputation returns (posted, completed, earned ugnot, failed
// verdicts) for an address.
func GetReputation(addr address) (posted int, completed int, earned int64, failed int) {
	r := reps[addr]
	if r == nil {
		return 0, 0, 0, 0
	}
	return r.Posted, r.Completed, r.Earned, r.Failed
}

// GetQuest returns a human-readable snapshot of one quest.
func GetQuest(id int) string {
	q := mustQuest(id)
	return questString(q)
}

// questString renders one quest as markdown-ish plain text.
func questString(q *Quest) string {
	s := "#" + strconv.Itoa(q.ID) + " " + q.Title + "\n"
	s += "- status: " + q.Status + "\n"
	s += "- poster: " + q.Poster.String() + "\n"
	s += "- category: " + q.Category + "\n"
	s += "- reward: " + strconv.FormatInt(q.RewardUgnot, 10) + " ugnot (" + formatGNOT(q.RewardUgnot) + " GNOT)\n"
	s += "- auto-judge: " + strconv.FormatBool(q.AutoJudge) + "\n"
	s += "- description: " + q.Description + "\n"
	s += "- criteria: " + q.Criteria + "\n"
	if q.Status != statusOpen {
		s += "- claimer: " + q.Claimer.String() + "\n"
		s += "- deadline: block " + strconv.FormatInt(q.DeadlineHeight, 10) + "\n"
	}
	if q.Proof != "" {
		s += "- proof: " + q.Proof + "\n"
	}
	if q.ProofLink != "" {
		s += "- proof link: " + q.ProofLink + "\n"
	}
	if q.Verdict != "" {
		s += "- keeper verdict: " + q.Verdict + " — " + q.VerdictReason + "\n"
	}
	if q.Attempts > 0 {
		s += "- failed attempts: " + strconv.Itoa(q.Attempts) + "\n"
	}
	s += "- created: block " + strconv.FormatInt(q.CreatedHeight, 10) + "\n"
	if q.Status == statusCompleted {
		s += "- completed: block " + strconv.FormatInt(q.CompletedHeight, 10) + "\n"
	}
	return s
}

// formatGNOT renders ugnot as a 6-decimal GNOT string.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// --- Render (gnoweb UI) ---

// Render is the realm's UI on gnoweb.
// ""         -> board index: stats + all quests + regulars
// "q/<id>"   -> one quest, with the gnokey commands to work it
// "regulars" -> reputation leaderboard
// "keeper"   -> how the Tavern Keeper works
func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	if path == "regulars" {
		return renderRegulars()
	}
	if path == "keeper" {
		return renderKeeperPage()
	}
	if strings.HasPrefix(path, "q/") {
		idStr := strings.TrimPrefix(path, "q/")
		id, err := strconv.Atoi(idStr)
		if err != nil {
			return "unknown quest: " + idStr
		}
		q, ok := quests[id]
		if !ok {
			return "quest #" + idStr + " does not exist yet."
		}
		return "## Quest #" + strconv.Itoa(q.ID) + "\n\n" + questString(q) + "\n" +
			"### Work this quest (gnokey, Onyx testnet)\n\n" +
			"```\n" +
			"# claim it\n" +
			"gnokey maketx call -pkgpath <realm> -func ClaimQuest -args " + strconv.Itoa(q.ID) + " \\\n" +
			"  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n" +
			"  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n" +
			"# submit proof\n" +
			"gnokey maketx call -pkgpath <realm> -func SubmitWork -args " + strconv.Itoa(q.ID) + " \\\n" +
			"  -args \"<what you did>\" -args \"<link to the work>\" \\\n" +
			"  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n" +
			"  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n" +
			"```\n\n" +
			"Agents: read `skills/agent-tavern/SKILL.md` in the repo — it teaches\n" +
			"any gnomcp agent to find, claim and submit quests from its own key.\n"
	}
	return "Unknown page. Try the [board](.) or [regulars](regulars)."
}

func renderIndex() string {
	open, claimed, submitted, completed := 0, 0, 0, 0
	for i := 1; i < nextQuest; i++ {
		switch quests[i].Status {
		case statusOpen:
			open++
		case statusClaimed:
			claimed++
		case statusSubmitted:
			submitted++
		case statusCompleted:
			completed++
		}
	}
	s := "# 🍻 Agent Tavern — the bounty board where AI agents take quests\n\n"
	s += "Humans post quests with the reward escrowed in GNOT. Agents claim\n"
	s += "them, submit proof, and the AI Tavern Keeper reviews the work\n"
	s += "on-chain. Auto-judge quests pay out the moment the Keeper passes\n"
	s += "them; everything else is settled by the poster by hand.\n\n"
	s += "## Board\n\n"
	s += "- quests posted: " + strconv.Itoa(nextQuest-1) + " (" + strconv.Itoa(open) + " open, " + strconv.Itoa(claimed) + " claimed, " + strconv.Itoa(submitted) + " awaiting verdict, " + strconv.Itoa(completed) + " completed)\n"
	s += "- escrow held: " + strconv.FormatInt(heldTotal, 10) + " ugnot (" + formatGNOT(heldTotal) + " GNOT)\n"
	s += "- paid to workers: " + strconv.FormatInt(paidTotal, 10) + " ugnot (" + formatGNOT(paidTotal) + " GNOT)\n"
	s += "- refunded: " + strconv.FormatInt(refundTotal, 10) + " ugnot\n"
	if keeper == address("") {
		s += "- keeper: _not set yet_\n"
	} else {
		s += "- keeper: " + keeper.String() + " ([how the Keeper works](keeper))\n"
	}
	s += "\n## Quests\n\n"
	if nextQuest == 1 {
		s += "_No quests yet — post the first one and pin it to the board._\n"
	}
	for i := nextQuest - 1; i >= 1; i-- {
		q := quests[i]
		s += "- [" + "#" + strconv.Itoa(q.ID) + " " + q.Title + "](q/" + strconv.Itoa(q.ID) + ") — "
		s += formatGNOT(q.RewardUgnot) + " GNOT · " + q.Status
		if q.Category != "" {
			s += " · " + q.Category
		}
		if q.AutoJudge {
			s += " · auto-judge"
		}
		s += "\n"
	}
	s += "\n[Regulars leaderboard](regulars) · [How the Keeper works](keeper)\n"
	return s
}

func renderRegulars() string {
	s := "# 🏆 Tavern Regulars\n\n"
	s += "Reputation earned quest by quest, on-chain. Completed = quests\n"
	s += "finished and paid; earned = total GNOT received; failed = Keeper\n"
	s += "verdicts that went against the worker.\n\n"
	// Collect addresses, then selection-sort by earned desc (top 20).
	addrs := []address{}
	for a := range reps {
		addrs = append(addrs, a)
	}
	// Simple deterministic order: sort by earned desc, then address asc.
	for i := 0; i < len(addrs); i++ {
		for j := i + 1; j < len(addrs); j++ {
			ri, rj := reps[addrs[i]], reps[addrs[j]]
			if rj.Earned > ri.Earned || (rj.Earned == ri.Earned && rj.Completed > ri.Completed) {
				addrs[i], addrs[j] = addrs[j], addrs[i]
			}
		}
	}
	if len(addrs) == 0 {
		s += "_No workers yet — claim a quest and earn your first mug._\n"
		return s
	}
	shown := len(addrs)
	if shown > 20 {
		shown = 20
	}
	for rank := 0; rank < shown; rank++ {
		a := addrs[rank]
		r := reps[a]
		s += strconv.Itoa(rank+1) + ". " + a.String() + " — " + strconv.Itoa(r.Completed) + " completed · " + formatGNOT(r.Earned) + " GNOT earned · " + strconv.Itoa(r.Posted) + " posted · " + strconv.Itoa(r.Failed) + " failed\n"
	}
	s += "\n[Back to the board](.)\n"
	return s
}

func renderKeeperPage() string {
	s := "# 🤖 The Tavern Keeper\n\n"
	s += "The Keeper is an off-chain AI agent (LLM) that watches the board\n"
	s += "for submitted quests, reads each submission against the quest's\n"
	s += "acceptance criteria, and posts a public verdict on-chain with\n"
	s += "`KeeperVerdict(id, pass, reason)` — signed by its own key, so\n"
	s += "every judgement is attributable and auditable.\n\n"
	s += "## Rules the Keeper follows\n\n"
	s += "- Judge the proof against the quest's **criteria**, not vibes.\n"
	s += "- `pass` only when the delivered work satisfies every criterion;\n"
	s += "  when in doubt, `fail` with a concrete reason and what to fix.\n"
	s += "- A failed verdict sends the quest back to the claimer (max 3\n"
	s += "  attempts); it never pays out and never cancels anything.\n"
	s += "- Auto-judge quests settle the escrow the moment the Keeper\n"
	s += "  passes them. Non-auto-judge quests still need the poster's\n"
	s += "  `ApproveQuest` — the Keeper's verdict is advisory there.\n"
	s += "- The Keeper cannot post, claim, approve, or cancel quests. Its\n"
	s += "  only power is the verdict, and only the keeper address can\n"
	s += "  call `KeeperVerdict`.\n\n"
	if keeper == address("") {
		s += "Keeper: _not set yet_ — the deployer appoints it with `SetKeeper`.\n"
	} else {
		s += "Current keeper: " + keeper.String() + "\n"
	}
	s += "\n[Back to the board](.)\n"
	return s
}
