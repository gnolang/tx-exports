// Package tavernboard implements TavernBoard: a trustless on-chain Guild Quest Escrow,
// Milestone Proof-of-Work Jury, Soulbound Reputation Ledger, and JSON/gnoweb Gateway
// built natively for Gno.land (Gnome Tavern Hackathon).
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	StatusOpen      = "OPEN"
	StatusAwarded   = "AWARDED"
	StatusReclaimed = "RECLAIMED"

	MinQuestEscrowUgnot int64 = 100_000 // 0.1 GNOT minimum escrow
	GuildFeeBps         int64 = 100     // 1.00% sustainable guild treasury fee
)

// ProofSubmission records a hunter's verifiable deliverable for a quest.
type ProofSubmission struct {
	ID           int
	Hunter       address
	RepoURL      string
	CommitSHA    string
	Summary      string
	SubmittedBlk int64
	Endorsements []address
}

// Quest represents an escrowed bounty posted in the Gnome Tavern.
type Quest struct {
	ID             int
	Patron         address
	Title          string
	Category       string
	SpecMarkdown   string
	RewardUgnot    int64
	CreatedHeight  int64
	DeadlineHeight int64
	Status         string
	Winner         address
	WinningProofID int
	Submissions    []*ProofSubmission
}

// HunterProfile tracks soulbound on-chain reputation & lifetime earnings.
type HunterProfile struct {
	Addr            address
	QuestsWon       int
	ProofsSubmitted int
	EndorsementsGot int
	EarnedUgnot     int64
	TavernXP        int64
}

var (
	quests          []*Quest
	hunters         []*HunterProfile
	guildTreasury   int64
	totalEscrowed   int64
	totalPaidUgnot  int64
	protocolFounder address
)

func init(cur realm) {
	protocolFounder = cur.Previous().Address()
}

// PostQuest locks native ugnot in the realm's escrow vault and opens a new quest.
//
// Security invariant (Effective Gno): asserts cur.Previous().IsUserCall() before
// reading unsafe.OriginSend() so intermediate realms or `maketx run` scripts cannot
// spoof phantom send envelopes against pre-existing escrow reserves.
func PostQuest(
	cur realm,
	title string,
	category string,
	specMarkdown string,
	durationBlocks int64,
) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct EOA user-call (maketx call) accepted for coin escrow")
	}
	title = strings.TrimSpace(title)
	category = strings.TrimSpace(category)
	specMarkdown = strings.TrimSpace(specMarkdown)
	if len(title) < 4 || len(title) > 120 {
		panic("quest title must be between 4 and 120 characters")
	}
	if category == "" {
		category = "Realms & dApps"
	}
	if durationBlocks < 20 {
		panic("durationBlocks must be at least 20 blocks")
	}

	sent := unsafe.OriginSend()
	escrowAmt := sent.AmountOf("ugnot")
	if escrowAmt < MinQuestEscrowUgnot {
		panic("minimum quest escrow is 100000ugnot (0.1 GNOT)")
	}

	patron := cur.Previous().Address()
	nowHeight := runtime.ChainHeight()
	qid := len(quests) + 1

	q := &Quest{
		ID:             qid,
		Patron:         patron,
		Title:          title,
		Category:       category,
		SpecMarkdown:   specMarkdown,
		RewardUgnot:    escrowAmt,
		CreatedHeight:  nowHeight,
		DeadlineHeight: nowHeight + durationBlocks,
		Status:         StatusOpen,
		Submissions:    []*ProofSubmission{},
	}
	quests = append(quests, q)
	totalEscrowed += escrowAmt

	chain.Emit(
		"QuestPosted",
		"quest_id", strconv.Itoa(qid),
		"patron", patron.String(),
		"reward_ugnot", strconv.FormatInt(escrowAmt, 10),
		"deadline_height", strconv.FormatInt(q.DeadlineHeight, 10),
	)
	return qid
}

// SubmitProof registers a verifiable code/deliverable proof for an open quest.
func SubmitProof(
	cur realm,
	questID int,
	repoURL string,
	commitSHA string,
	summary string,
) int {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.Patron {
		panic("patron cannot submit proof to own quest")
	}
	repoURL = strings.TrimSpace(repoURL)
	commitSHA = strings.TrimSpace(commitSHA)
	summary = strings.TrimSpace(summary)
	if repoURL == "" || summary == "" {
		panic("repoURL and summary are required")
	}

	for _, existing := range q.Submissions {
		if existing.Hunter == caller {
			panic("hunter already submitted proof for this quest")
		}
	}

	pid := len(q.Submissions) + 1
	sub := &ProofSubmission{
		ID:           pid,
		Hunter:       caller,
		RepoURL:      repoURL,
		CommitSHA:    commitSHA,
		Summary:      summary,
		SubmittedBlk: runtime.ChainHeight(),
		Endorsements: []address{},
	}
	q.Submissions = append(q.Submissions, sub)

	hp := getOrCreateHunter(caller)
	hp.ProofsSubmitted++
	hp.TavernXP += 15

	chain.Emit(
		"ProofSubmitted",
		"quest_id", strconv.Itoa(questID),
		"proof_id", strconv.Itoa(pid),
		"hunter", caller.String(),
	)
	return pid
}

// EndorseProof lets community builders attest to a proof's engineering quality (1 vote per address).
func EndorseProof(cur realm, questID int, proofID int) int {
	voter := cur.Previous().Address()
	q := mustGetQuest(questID)
	sub := mustGetProof(q, proofID)
	if voter == sub.Hunter {
		panic("cannot self-endorse own submission")
	}
	for _, prev := range sub.Endorsements {
		if prev == voter {
			panic("duplicate endorsement not allowed")
		}
	}

	sub.Endorsements = append(sub.Endorsements, voter)
	hp := getOrCreateHunter(sub.Hunter)
	hp.EndorsementsGot++
	hp.TavernXP += 10

	chain.Emit(
		"ProofEndorsed",
		"quest_id", strconv.Itoa(questID),
		"proof_id", strconv.Itoa(proofID),
		"endorser", voter.String(),
	)
	return len(sub.Endorsements)
}

// ApproveQuest atomically settles the escrowed ugnot to the winning hunter and updates XP.
func ApproveQuest(cur realm, questID int, proofID int) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)
	if caller != q.Patron {
		panic("only quest patron can approve payout")
	}
	if q.Status != StatusOpen {
		panic("quest already settled")
	}
	sub := mustGetProof(q, proofID)

	fee := (q.RewardUgnot * GuildFeeBps) / 10_000
	hunterPayout := q.RewardUgnot - fee

	q.Status = StatusAwarded
	q.Winner = sub.Hunter
	q.WinningProofID = sub.ID
	totalEscrowed -= q.RewardUgnot
	totalPaidUgnot += hunterPayout
	guildTreasury += fee

	hp := getOrCreateHunter(sub.Hunter)
	hp.QuestsWon++
	hp.EarnedUgnot += hunterPayout
	hp.TavernXP += 100 + (q.RewardUgnot / 100_000)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), sub.Hunter, chain.Coins{{Denom: "ugnot", Amount: hunterPayout}})

	chain.Emit(
		"QuestAwarded",
		"quest_id", strconv.Itoa(questID),
		"winner", sub.Hunter.String(),
		"payout_ugnot", strconv.FormatInt(hunterPayout, 10),
		"guild_fee_ugnot", strconv.FormatInt(fee, 10),
	)
}

// ReclaimExpiredQuest allows the patron to recover 100% of escrowed ugnot after DeadlineHeight
// if the quest has zero submissions (prevents patron rugging builders who already submitted work!).
func ReclaimExpiredQuest(cur realm, questID int) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)
	if caller != q.Patron {
		panic("only quest patron can reclaim")
	}
	if q.Status != StatusOpen {
		panic("quest already settled")
	}
	if runtime.ChainHeight() < q.DeadlineHeight {
		panic("quest deadline height has not expired yet")
	}
	if len(q.Submissions) > 0 {
		panic("cannot reclaim without review when hunter proofs exist")
	}

	q.Status = StatusReclaimed
	totalEscrowed -= q.RewardUgnot

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), q.Patron, chain.Coins{{Denom: "ugnot", Amount: q.RewardUgnot}})

	chain.Emit(
		"QuestReclaimed",
		"quest_id", strconv.Itoa(questID),
		"patron", q.Patron.String(),
		"refund_ugnot", strconv.FormatInt(q.RewardUgnot, 10),
	)
}

// HunterRankTier computes a soulbound guild rank from TavernXP.
func HunterRankTier(xp int64) string {
	if xp >= 500 {
		return "Grandmaster Gnome"
	}
	if xp >= 200 {
		return "Tavern Master"
	}
	if xp >= 80 {
		return "Journeyman Builder"
	}
	return "Apprentice Gnome"
}

// Render serves both rich gnoweb Markdown views and zero-gas structured JSON endpoints (`json/summary`).
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "json/summary" {
		return renderJSONSummary()
	}
	if strings.HasPrefix(path, "quest/") {
		idStr := strings.TrimPrefix(path, "quest/")
		qid, err := strconv.Atoi(idStr)
		if err != nil {
			return "# 404 — Invalid Quest ID\n"
		}
		return renderQuestDetail(qid)
	}
	if strings.HasPrefix(path, "hunter/") {
		addrStr := strings.TrimPrefix(path, "hunter/")
		return renderHunterProfile(address(addrStr))
	}
	return renderTavernHome()
}

func renderTavernHome() string {
	var sb strings.Builder
	sb.WriteString("# 🍺 TavernBoard — On-Chain Guild Quest Escrow & MCP Gateway\n\n")
	sb.WriteString("> Trustless `ugnot` bounty escrow, sybil-resistant peer endorsements, soulbound builder XP, and AI-ready `json/summary` ABCI queries on Gno.land.\n\n")

	sb.WriteString("## 📊 Live Tavern Telemetry\n\n")
	sb.WriteString("| Metric | On-Chain Value |\n| :--- | :--- |\n")
	sb.WriteString("| Total Quests Posted | **" + strconv.Itoa(len(quests)) + "** |\n")
	sb.WriteString("| Active Escrowed Pool | **" + formatGnot(totalEscrowed) + "** |\n")
	sb.WriteString("| Total Hunter Payouts | **" + formatGnot(totalPaidUgnot) + "** |\n")
	sb.WriteString("| Registered Guild Hunters | **" + strconv.Itoa(len(hunters)) + "** |\n\n")

	sb.WriteString("## ⚔️ Quest Board\n\n")
	if len(quests) == 0 {
		sb.WriteString("_No quests posted yet. Invoke `PostQuest` with `-send <amount>ugnot` to open the first bounty!_\n\n")
	} else {
		sb.WriteString("| ID | Status | Category | Quest Title | Reward | Proofs | Deadline Blk |\n")
		sb.WriteString("| :---: | :---: | :--- | :--- | :---: | :---: | :---: |\n")
		for i := len(quests) - 1; i >= 0; i-- {
			q := quests[i]
			sb.WriteString("| #" + strconv.Itoa(q.ID) +
				" | `" + q.Status + "`" +
				" | " + escapePipe(q.Category) +
				" | [" + escapePipe(q.Title) + "](?quest/" + strconv.Itoa(q.ID) + ")" +
				" | **" + formatGnot(q.RewardUgnot) + "**" +
				" | " + strconv.Itoa(len(q.Submissions)) +
				" | `" + strconv.FormatInt(q.DeadlineHeight, 10) + "` |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## 🏆 Guild Hunter Reputation Leaderboard\n\n")
	if len(hunters) == 0 {
		sb.WriteString("_No hunter profiles recorded yet._\n")
	} else {
		sb.WriteString("| Hunter | Rank Tier | Tavern XP | Quests Won | Earned |\n")
		sb.WriteString("| :--- | :--- | :---: | :---: | :---: |\n")
		for _, h := range hunters {
			sb.WriteString("| `" + h.Addr.String() + "` | **" + HunterRankTier(h.TavernXP) + "** | `" +
				strconv.FormatInt(h.TavernXP, 10) + " XP` | " + strconv.Itoa(h.QuestsWon) +
				" | **" + formatGnot(h.EarnedUgnot) + "** |\n")
		}
	}
	return sb.String()
}

func renderQuestDetail(questID int) string {
	if questID < 1 || questID > len(quests) {
		return "# Quest Not Found\n"
	}
	q := quests[questID-1]
	var sb strings.Builder
	sb.WriteString("# Quest #" + strconv.Itoa(q.ID) + ": " + q.Title + "\n\n")
	sb.WriteString("- **Status**: `" + q.Status + "`\n")
	sb.WriteString("- **Category**: " + q.Category + "\n")
	sb.WriteString("- **Patron**: `" + q.Patron.String() + "`\n")
	sb.WriteString("- **Escrow Reward**: **" + formatGnot(q.RewardUgnot) + "** (`" + strconv.FormatInt(q.RewardUgnot, 10) + "ugnot`)\n")
	sb.WriteString("- **Deadline Block**: `" + strconv.FormatInt(q.DeadlineHeight, 10) + "`\n")
	if q.Status == StatusAwarded {
		sb.WriteString("- **Winner**: `" + q.Winner.String() + "` (Proof #" + strconv.Itoa(q.WinningProofID) + ")\n")
	}
	sb.WriteString("\n## Specification\n\n" + q.SpecMarkdown + "\n\n")
	sb.WriteString("## Submitted Proofs (" + strconv.Itoa(len(q.Submissions)) + ")\n\n")
	for _, s := range q.Submissions {
		sb.WriteString("### Proof #" + strconv.Itoa(s.ID) + " by `" + s.Hunter.String() + "`\n")
		sb.WriteString("- **Repository**: " + s.RepoURL + "\n")
		sb.WriteString("- **Commit SHA**: `" + s.CommitSHA + "`\n")
		sb.WriteString("- **Endorsements**: " + strconv.Itoa(len(s.Endorsements)) + "\n")
		sb.WriteString("- **Summary**: " + s.Summary + "\n\n")
	}
	return sb.String()
}

func renderHunterProfile(addr address) string {
	for _, h := range hunters {
		if h.Addr == addr {
			return "# Hunter Profile: `" + h.Addr.String() + "`\n\n" +
				"- **Rank**: **" + HunterRankTier(h.TavernXP) + "**\n" +
				"- **Tavern XP**: `" + strconv.FormatInt(h.TavernXP, 10) + "`\n" +
				"- **Quests Won**: `" + strconv.Itoa(h.QuestsWon) + "`\n" +
				"- **Proofs Submitted**: `" + strconv.Itoa(h.ProofsSubmitted) + "`\n" +
				"- **Peer Endorsements**: `" + strconv.Itoa(h.EndorsementsGot) + "`\n" +
				"- **Total Earned**: **" + formatGnot(h.EarnedUgnot) + "**\n"
		}
	}
	return "# Hunter Not Found\n"
}

func renderJSONSummary() string {
	var sb strings.Builder
	sb.WriteString(`{"totalQuests":` + strconv.Itoa(len(quests)) +
		`,"activeEscrowedUgnot":` + strconv.FormatInt(totalEscrowed, 10) +
		`,"totalPaidUgnot":` + strconv.FormatInt(totalPaidUgnot, 10) +
		`,"guildTreasuryUgnot":` + strconv.FormatInt(guildTreasury, 10) +
		`,"quests":[`)
	for i, q := range quests {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"id":` + strconv.Itoa(q.ID) +
			`,"patron":"` + escapeJSON(q.Patron.String()) + `"` +
			`,"title":"` + escapeJSON(q.Title) + `"` +
			`,"category":"` + escapeJSON(q.Category) + `"` +
			`,"spec":"` + escapeJSON(q.SpecMarkdown) + `"` +
			`,"rewardUgnot":` + strconv.FormatInt(q.RewardUgnot, 10) +
			`,"createdHeight":` + strconv.FormatInt(q.CreatedHeight, 10) +
			`,"deadlineHeight":` + strconv.FormatInt(q.DeadlineHeight, 10) +
			`,"status":"` + q.Status + `"` +
			`,"winner":"` + escapeJSON(q.Winner.String()) + `"` +
			`,"proofCount":` + strconv.Itoa(len(q.Submissions)) + `}`)
	}
	sb.WriteString(`],"hunters":[`)
	for i, h := range hunters {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"address":"` + escapeJSON(h.Addr.String()) + `"` +
			`,"rank":"` + HunterRankTier(h.TavernXP) + `"` +
			`,"xp":` + strconv.FormatInt(h.TavernXP, 10) +
			`,"questsWon":` + strconv.Itoa(h.QuestsWon) +
			`,"proofsSubmitted":` + strconv.Itoa(h.ProofsSubmitted) +
			`,"endorsements":` + strconv.Itoa(h.EndorsementsGot) +
			`,"earnedUgnot":` + strconv.FormatInt(h.EarnedUgnot, 10) + `}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func mustGetQuest(questID int) *Quest {
	if questID < 1 || questID > len(quests) {
		panic("quest does not exist")
	}
	return quests[questID-1]
}

func mustGetProof(q *Quest, proofID int) *ProofSubmission {
	if proofID < 1 || proofID > len(q.Submissions) {
		panic("proof submission does not exist")
	}
	return q.Submissions[proofID-1]
}

func getOrCreateHunter(addr address) *HunterProfile {
	for _, h := range hunters {
		if h.Addr == addr {
			return h
		}
	}
	h := &HunterProfile{Addr: addr}
	hunters = append(hunters, h)
	return h
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	rem := (ugnot % 1_000_000) / 10_000
	remStr := strconv.FormatInt(rem, 10)
	if rem < 10 {
		remStr = "0" + remStr
	}
	return strconv.FormatInt(whole, 10) + "." + remStr + " GNOT"
}

func escapePipe(s string) string {
	return strings.ReplaceAll(s, "|", "\\|")
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", "")
	return s
}
