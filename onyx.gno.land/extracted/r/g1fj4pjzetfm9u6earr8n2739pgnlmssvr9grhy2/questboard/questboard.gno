// Package questboard implements QuestVault: a trust-minimized on-chain
// micro-bounty and milestone escrow board on Gno.land with native ugnot
// custody, verifiable work proof submissions, neutral arbiter dispute
// splitting, and permissionless timeout refund safety.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/escrowmath"
)

const (
	DenomUGNOT       = "ugnot"
	MinDepositUGNOT  = 1_000 // 0.001 GNOT minimum to prevent spam quests
	MaxDurationBlock = 2_000_000
	realmWebPath     = "/r/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/questboard"
)

// Submission records a contributor's verifiable proof-of-work entry.
type Submission struct {
	ID             uint64
	QuestID        uint64
	Worker         address
	DeliverableURL string
	ProofHash      string
	Summary        string
	SubmittedAt    int64
}

// Quest represents an escrowed micro-bounty funded with real ugnot.
type Quest struct {
	ID               uint64
	Creator          address
	Arbiter          address
	ArbiterFeeBps    int64
	Title            string
	SpecSummary      string
	SpecURL          string
	EscrowUGNOT      int64
	CreatedHeight    int64
	DeadlineHeight   int64
	Status           escrowmath.Status
	Submissions      []*Submission
	WinnerSubmission uint64
	DisputeSubID     uint64
	DisputeReason    string
	ResolutionNote   string
	SettledHeight    int64
}

// UserStats tracks on-chain reputation per Gno address.
type UserStats struct {
	QuestsCreated   int
	QuestsCompleted int
	TotalEarned     int64
	TotalFunded     int64
}

var (
	nextQuestID      uint64 = 1
	nextSubmissionID uint64 = 1
	quests           []*Quest
	questByID        = make(map[uint64]*Quest)
	userStats        = make(map[address]*UserStats)
	userOrder        []address
	totalEscrowed    int64
	totalSettledVol  int64
	totalRefundedVol int64
)

func getOrInitStats(addr address) *UserStats {
	st, ok := userStats[addr]
	if !ok {
		st = &UserStats{}
		userStats[addr] = st
		userOrder = append(userOrder, addr)
	}
	return st
}

func routeLink(subpath string) string {
	if subpath == "" {
		return realmWebPath
	}
	return realmWebPath + ":" + subpath
}

func shortAddr(addr address) string {
	s := string(addr)
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-6:]
}

func mdLink(url string) string {
	u := strings.TrimSpace(url)
	if strings.HasPrefix(u, "https://") || strings.HasPrefix(u, "http://") {
		return "[" + u + "](" + u + ")"
	}
	return u
}

// CreateQuest locks sent ugnot into realm escrow for a new bounty/milestone.
// Call with `-send <amount>ugnot` via `gnokey maketx call`.
func CreateQuest(
	cur realm,
	title string,
	specSummary string,
	specURL string,
	arbiterAddr string,
	arbiterFeeBps int64,
	durationBlocks int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("CreateQuest requires a direct user call (maketx call)")
	}
	title = strings.TrimSpace(title)
	specSummary = strings.TrimSpace(specSummary)
	specURL = strings.TrimSpace(specURL)
	if len(title) < 3 || len(title) > 140 {
		panic("title must be 3..140 characters")
	}
	if len(specSummary) < 5 || len(specSummary) > 2000 {
		panic("specSummary must be 5..2000 characters")
	}
	if durationBlocks <= 0 || durationBlocks > MaxDurationBlock {
		panic("durationBlocks must be between 1 and 2000000")
	}
	if arbiterFeeBps < 0 || arbiterFeeBps > escrowmath.MaxArbiterFeeBps {
		panic("arbiterFeeBps must be 0..1000 (max 10%)")
	}

	caller := cur.Previous().Address()
	arbiter := address(strings.TrimSpace(arbiterAddr))
	if arbiter != "" {
		if !arbiter.IsValid() {
			panic("invalid arbiter address")
		}
		if arbiter == caller {
			panic("arbiter cannot be the quest creator")
		}
	}

	sent := unsafe.OriginSend()
	deposit := sent.AmountOf(DenomUGNOT)
	if deposit < MinDepositUGNOT {
		panic("must send at least 1000 ugnot with CreateQuest")
	}
	if len(sent) != 1 {
		panic("only ugnot deposits are supported")
	}

	nowH := runtime.ChainHeight()
	id := nextQuestID
	nextQuestID++

	q := &Quest{
		ID:             id,
		Creator:        caller,
		Arbiter:        arbiter,
		ArbiterFeeBps:  arbiterFeeBps,
		Title:          title,
		SpecSummary:    specSummary,
		SpecURL:        specURL,
		EscrowUGNOT:    deposit,
		CreatedHeight:  nowH,
		DeadlineHeight: nowH + durationBlocks,
		Status:         escrowmath.StatusOpen,
	}
	quests = append(quests, q)
	questByID[id] = q
	totalEscrowed += deposit

	st := getOrInitStats(caller)
	st.QuestsCreated++
	st.TotalFunded += deposit

	chain.Emit(
		"QuestCreated",
		"quest_id", strconv.FormatUint(id, 10),
		"creator", string(caller),
		"escrow_ugnot", strconv.FormatInt(deposit, 10),
		"deadline_height", strconv.FormatInt(q.DeadlineHeight, 10),
	)
	return id
}

// SubmitWork attaches a contributor's deliverable link and verifiable proof hash
// (e.g. Git commit SHA or SHA-256 artifact digest) to an OPEN quest.
func SubmitWork(
	cur realm,
	questID uint64,
	deliverableURL string,
	proofHash string,
	summary string,
) uint64 {
	q := mustGetQuest(questID)
	if q.Status != escrowmath.StatusOpen {
		panic("quest is not open for submissions")
	}
	nowH := runtime.ChainHeight()
	if escrowmath.IsExpired(nowH, q.DeadlineHeight) {
		panic("quest submission deadline has passed")
	}
	caller := cur.Previous().Address()
	if caller == q.Creator {
		panic("quest creator cannot submit work to own quest")
	}
	if q.Arbiter != "" && caller == q.Arbiter {
		panic("arbiter cannot submit work to a quest they arbitrate")
	}
	deliverableURL = strings.TrimSpace(deliverableURL)
	summary = strings.TrimSpace(summary)
	if len(deliverableURL) < 8 || len(deliverableURL) > 500 {
		panic("deliverableURL must be 8..500 characters")
	}
	if err := escrowmath.ValidateProofHash(proofHash); err != nil {
		panic(err.Error())
	}
	if len(summary) < 3 || len(summary) > 1000 {
		panic("summary must be 3..1000 characters")
	}

	sid := nextSubmissionID
	nextSubmissionID++
	sub := &Submission{
		ID:             sid,
		QuestID:        questID,
		Worker:         caller,
		DeliverableURL: deliverableURL,
		ProofHash:      strings.TrimSpace(proofHash),
		Summary:        summary,
		SubmittedAt:    nowH,
	}
	q.Submissions = append(q.Submissions, sub)
	getOrInitStats(caller)

	chain.Emit(
		"WorkSubmitted",
		"quest_id", strconv.FormatUint(questID, 10),
		"submission_id", strconv.FormatUint(sid, 10),
		"worker", string(caller),
		"proof_hash", sub.ProofHash,
	)
	return sid
}

// ApproveAndPay lets the quest creator approve a winning submission and
// immediately release 100% of escrowed ugnot to the contributor (0% fee on
// happy-path settlement).
func ApproveAndPay(cur realm, questID uint64, submissionID uint64) {
	q := mustGetQuest(questID)
	caller := cur.Previous().Address()
	if caller != q.Creator {
		panic("only quest creator can approve and pay")
	}
	if !escrowmath.CanTransition(q.Status, escrowmath.StatusSettled) || q.Status != escrowmath.StatusOpen {
		panic("quest must be OPEN to approve directly")
	}
	sub := mustFindSubmission(q, submissionID)

	payout := q.EscrowUGNOT
	q.Status = escrowmath.StatusSettled
	q.WinnerSubmission = sub.ID
	q.SettledHeight = runtime.ChainHeight()
	q.ResolutionNote = "Approved by creator"
	totalEscrowed -= payout
	totalSettledVol += payout

	wst := getOrInitStats(sub.Worker)
	wst.QuestsCompleted++
	wst.TotalEarned += payout

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), sub.Worker, chain.NewCoins(chain.NewCoin(DenomUGNOT, payout)))

	chain.Emit(
		"QuestSettled",
		"quest_id", strconv.FormatUint(questID, 10),
		"submission_id", strconv.FormatUint(sub.ID, 10),
		"worker", string(sub.Worker),
		"payout_ugnot", strconv.FormatInt(payout, 10),
	)
}

// OpenDispute escalates a quest with an existing submission to the designated
// neutral arbiter. Callable by either the quest creator or the submission author.
func OpenDispute(cur realm, questID uint64, submissionID uint64, reason string) {
	q := mustGetQuest(questID)
	if q.Arbiter == "" {
		panic("quest has no designated arbiter")
	}
	if !escrowmath.CanTransition(q.Status, escrowmath.StatusDisputed) {
		panic("quest cannot be disputed in current status")
	}
	sub := mustFindSubmission(q, submissionID)
	caller := cur.Previous().Address()
	if caller != q.Creator && caller != sub.Worker {
		panic("only creator or submitter can open a dispute")
	}
	reason = strings.TrimSpace(reason)
	if len(reason) < 5 || len(reason) > 1000 {
		panic("dispute reason must be 5..1000 characters")
	}

	q.Status = escrowmath.StatusDisputed
	q.DisputeSubID = sub.ID
	q.DisputeReason = reason

	chain.Emit(
		"DisputeOpened",
		"quest_id", strconv.FormatUint(questID, 10),
		"submission_id", strconv.FormatUint(sub.ID, 10),
		"opened_by", string(caller),
		"arbiter", string(q.Arbiter),
	)
}

// ResolveDispute allows the designated arbiter to split escrowed ugnot between
// contributor and creator (workerShareBps in 0..10000), collecting the agreed
// arbiterFeeBps. Uses escrowmath.ComputeDisputeSplit for zero-dust conservation.
func ResolveDispute(cur realm, questID uint64, workerShareBps int64, resolutionNote string) {
	q := mustGetQuest(questID)
	if q.Status != escrowmath.StatusDisputed {
		panic("quest is not in DISPUTED status")
	}
	caller := cur.Previous().Address()
	if caller != q.Arbiter {
		panic("only designated arbiter can resolve dispute")
	}
	sub := mustFindSubmission(q, q.DisputeSubID)
	split, err := escrowmath.ComputeDisputeSplit(q.EscrowUGNOT, q.ArbiterFeeBps, workerShareBps)
	if err != nil {
		panic(err.Error())
	}

	totalEscrowed -= q.EscrowUGNOT
	q.SettledHeight = runtime.ChainHeight()
	q.ResolutionNote = strings.TrimSpace(resolutionNote)
	if split.WorkerAmount > 0 {
		q.Status = escrowmath.StatusSettled
		q.WinnerSubmission = sub.ID
		totalSettledVol += split.WorkerAmount
		wst := getOrInitStats(sub.Worker)
		wst.QuestsCompleted++
		wst.TotalEarned += split.WorkerAmount
	} else {
		q.Status = escrowmath.StatusRefunded
		totalRefundedVol += split.CreatorAmount
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if split.WorkerAmount > 0 {
		b.SendCoins(realmAddr, sub.Worker, chain.NewCoins(chain.NewCoin(DenomUGNOT, split.WorkerAmount)))
	}
	if split.CreatorAmount > 0 {
		b.SendCoins(realmAddr, q.Creator, chain.NewCoins(chain.NewCoin(DenomUGNOT, split.CreatorAmount)))
	}
	if split.ArbiterAmount > 0 {
		b.SendCoins(realmAddr, q.Arbiter, chain.NewCoins(chain.NewCoin(DenomUGNOT, split.ArbiterAmount)))
	}

	chain.Emit(
		"DisputeResolved",
		"quest_id", strconv.FormatUint(questID, 10),
		"worker_ugnot", strconv.FormatInt(split.WorkerAmount, 10),
		"creator_ugnot", strconv.FormatInt(split.CreatorAmount, 10),
		"arbiter_ugnot", strconv.FormatInt(split.ArbiterAmount, 10),
	)
}

// ClaimTimeoutRefund is a permissionless safety valve: once deadlineHeight has
// passed on an OPEN quest, anyone can trigger a full refund back to the creator.
func ClaimTimeoutRefund(cur realm, questID uint64) {
	q := mustGetQuest(questID)
	if q.Status != escrowmath.StatusOpen {
		panic("timeout refund only applies to OPEN quests")
	}
	nowH := runtime.ChainHeight()
	if !escrowmath.IsExpired(nowH, q.DeadlineHeight) {
		panic("quest deadline has not yet passed")
	}

	refund := q.EscrowUGNOT
	q.Status = escrowmath.StatusRefunded
	q.SettledHeight = nowH
	q.ResolutionNote = "Expired without settlement; refunded to creator"
	totalEscrowed -= refund
	totalRefundedVol += refund

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), q.Creator, chain.NewCoins(chain.NewCoin(DenomUGNOT, refund)))

	chain.Emit(
		"QuestRefunded",
		"quest_id", strconv.FormatUint(questID, 10),
		"creator", string(q.Creator),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

// GetQuestSummary returns a read-only summary string for quick RPC inspection.
func GetQuestSummary(questID uint64) string {
	q := mustGetQuest(questID)
	return "#" + strconv.FormatUint(q.ID, 10) + " [" + string(q.Status) + "] " + q.Title + " — " + escrowmath.FormatUGNOT(q.EscrowUGNOT)
}

func mustGetQuest(id uint64) *Quest {
	q, ok := questByID[id]
	if !ok {
		panic("quest not found: " + strconv.FormatUint(id, 10))
	}
	return q
}

func mustFindSubmission(q *Quest, subID uint64) *Submission {
	for _, s := range q.Submissions {
		if s.ID == subID {
			return s
		}
	}
	panic("submission not found on quest")
}

// Render serves a full interactive Markdown dashboard via gnoweb using
// root-relative gnoweb paths so every link works reliably in any browser.
func Render(path string) string {
	p := strings.Trim(path, "/")
	if p == "" {
		return renderHome()
	}
	if p == "leaderboard" {
		return renderLeaderboard()
	}
	if strings.HasPrefix(p, "quest/") {
		idStr := strings.TrimPrefix(p, "quest/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# QuestVault\n\nInvalid quest ID: `" + idStr + "`\n\n[Back to Board](" + routeLink("") + ")"
		}
		q, ok := questByID[id]
		if !ok {
			return "# QuestVault\n\nQuest #" + idStr + " not found.\n\n[Back to Board](" + routeLink("") + ")"
		}
		return renderQuestDetail(q)
	}
	if strings.HasPrefix(p, "user/") {
		addr := address(strings.TrimPrefix(p, "user/"))
		return renderUser(addr)
	}
	return "# QuestVault\n\nUnknown route: `" + path + "`\n\n[Back to Board](" + routeLink("") + ")"
}

func renderHome() string {
	var sb strings.Builder
	nowH := runtime.ChainHeight()

	sb.WriteString("# QuestVault — Trust-Minimized Micro-Bounty Escrow\n\n")
	sb.WriteString("Native `ugnot` escrow custody, verifiable proof-of-work submissions, zero-dust arbiter dispute splits ([`p/.../escrowmath`](/p/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/escrowmath)), and permissionless timeout refunds.\n\n")
	sb.WriteString("[Board](" + routeLink("") + ") | [Leaderboard](" + routeLink("leaderboard") + ") | [Create Quest (Tx Helper)](?help&__func=CreateQuest)\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Metric | Value |\n| :--- | :--- |\n")
	sb.WriteString("| Block Height | `" + strconv.FormatInt(nowH, 10) + "` |\n")
	sb.WriteString("| Total Quests | " + strconv.Itoa(len(quests)) + " |\n")
	sb.WriteString("| Active Escrowed TVL | " + escrowmath.FormatUGNOT(totalEscrowed) + " |\n")
	sb.WriteString("| Total Settled to Workers | " + escrowmath.FormatUGNOT(totalSettledVol) + " |\n")
	sb.WriteString("| Total Refunded | " + escrowmath.FormatUGNOT(totalRefundedVol) + " |\n\n")

	sb.WriteString("## Quests\n\n")
	if len(quests) == 0 {
		sb.WriteString("_No quests created yet. Fund the first quest using `CreateQuest` with `-send 1000000ugnot`._\n")
		return sb.String()
	}

	sb.WriteString("| ID | State | Quest | Escrow | Subs | Left |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(quests) - 1; i >= 0; i-- {
		q := quests[i]
		idStr := strconv.FormatUint(q.ID, 10)
		rem := escrowmath.BlocksRemaining(nowH, q.DeadlineHeight)
		sb.WriteString("| [#" + idStr + "](" + routeLink("quest/"+idStr) + ") | **" + string(q.Status) + "** | [" + q.Title + "](" + routeLink("quest/"+idStr) + ") | " + escrowmath.FormatUGNOT(q.EscrowUGNOT) + " | " + strconv.Itoa(len(q.Submissions)) + " | " + strconv.FormatInt(rem, 10) + " |\n")
	}
	return sb.String()
}

func renderQuestDetail(q *Quest) string {
	var sb strings.Builder
	nowH := runtime.ChainHeight()
	idStr := strconv.FormatUint(q.ID, 10)

	sb.WriteString("# Quest #" + idStr + ": " + q.Title + "\n\n")
	sb.WriteString("[Back to Board](" + routeLink("") + ") | [Leaderboard](" + routeLink("leaderboard") + ") | [Submit Work](?help&__func=SubmitWork) | [Approve & Pay](?help&__func=ApproveAndPay) | [Open Dispute](?help&__func=OpenDispute)\n\n")

	sb.WriteString("- **Status:** **" + string(q.Status) + "**\n")
	sb.WriteString("- **Escrow:** " + escrowmath.FormatUGNOT(q.EscrowUGNOT) + "\n")
	sb.WriteString("- **Creator:** [`" + string(q.Creator) + "`](" + routeLink("user/"+string(q.Creator)) + ")\n")
	if q.Arbiter != "" {
		sb.WriteString("- **Arbiter:** `" + string(q.Arbiter) + "` (fee: " + strconv.FormatInt(q.ArbiterFeeBps, 10) + " bps)\n")
	} else {
		sb.WriteString("- **Arbiter:** None (timeout-refund protected)\n")
	}
	sb.WriteString("- **Deadline Block:** `" + strconv.FormatInt(q.DeadlineHeight, 10) + "` (" + strconv.FormatInt(escrowmath.BlocksRemaining(nowH, q.DeadlineHeight), 10) + " blocks remaining)\n")
	if q.SpecURL != "" {
		sb.WriteString("- **Specification URL:** " + mdLink(q.SpecURL) + "\n")
	}
	if q.ResolutionNote != "" {
		sb.WriteString("- **Resolution:** " + q.ResolutionNote + "\n")
	}
	sb.WriteString("\n## Specification\n\n" + q.SpecSummary + "\n\n")

	if q.Status == escrowmath.StatusDisputed {
		sb.WriteString("## Active Dispute\n\n")
		sb.WriteString("- Contested Submission ID: `#" + strconv.FormatUint(q.DisputeSubID, 10) + "`\n")
		sb.WriteString("- Reason: " + q.DisputeReason + "\n\n")
	}

	sb.WriteString("## Work Submissions (" + strconv.Itoa(len(q.Submissions)) + ")\n\n")
	if len(q.Submissions) == 0 {
		sb.WriteString("_No submissions yet._\n")
	} else {
		for _, s := range q.Submissions {
			badge := ""
			if q.WinnerSubmission == s.ID {
				badge = " **(WINNER)**"
			}
			sb.WriteString("### Submission #" + strconv.FormatUint(s.ID, 10) + badge + "\n")
			sb.WriteString("- **Worker:** [`" + string(s.Worker) + "`](" + routeLink("user/"+string(s.Worker)) + ")\n")
			sb.WriteString("- **Deliverable:** " + mdLink(s.DeliverableURL) + "\n")
			sb.WriteString("- **Proof Hash:** `" + s.ProofHash + "`\n")
			sb.WriteString("- **Summary:** " + s.Summary + "\n\n")
		}
	}
	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString("# QuestVault Leaderboard\n\n")
	sb.WriteString("[Back to Board](" + routeLink("") + ")\n\n")
	if len(userOrder) == 0 {
		sb.WriteString("_No participants yet._\n")
		return sb.String()
	}
	sb.WriteString("| Participant | Done | Earned | Posted | Funded |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- |\n")
	for _, addr := range userOrder {
		st := userStats[addr]
		sb.WriteString("| [`" + shortAddr(addr) + "`](" + routeLink("user/"+string(addr)) + ") | " +
			strconv.Itoa(st.QuestsCompleted) + " | " +
			escrowmath.FormatUGNOT(st.TotalEarned) + " | " +
			strconv.Itoa(st.QuestsCreated) + " | " +
			escrowmath.FormatUGNOT(st.TotalFunded) + " |\n")
	}
	return sb.String()
}

func renderUser(addr address) string {
	var sb strings.Builder
	sb.WriteString("# Participant `" + string(addr) + "`\n\n")
	sb.WriteString("[Back to Board](" + routeLink("") + ") | [Leaderboard](" + routeLink("leaderboard") + ")\n\n")
	st, ok := userStats[addr]
	if !ok {
		sb.WriteString("_No QuestVault activity recorded for this address yet._\n")
		return sb.String()
	}
	sb.WriteString("- **Quests Completed:** " + strconv.Itoa(st.QuestsCompleted) + "\n")
	sb.WriteString("- **Total Earned:** " + escrowmath.FormatUGNOT(st.TotalEarned) + "\n")
	sb.WriteString("- **Quests Created:** " + strconv.Itoa(st.QuestsCreated) + "\n")
	sb.WriteString("- **Total Funded:** " + escrowmath.FormatUGNOT(st.TotalFunded) + "\n")
	return sb.String()
}
