// Package milestone_vault implements MilestoneVault, an escrow and verifiable
// work-receipt realm for milestone-based contractor and grant payouts on Gno.land.
//
// Core safety invariants:
//   - Only direct EOA calls (cur.Previous().IsUserCall()) are accepted so
//     unsafe.OriginSend() reflects actual coins deposited to this realm.
//   - Escrowed ugnot equals the exact sum of milestone amounts at creation.
//   - State transitions (Released / Refunded / Cancelled) happen strictly before
//     banker.SendCoins transfers (checks-effects-interactions).
package milestone_vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	DenomUgnot     = "ugnot"
	MaxMilestones  = 10
	MaxDeadlineHrs = int64(24 * 365)
	RealmPath      = "gno.land/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault"
)

// Deal status constants.
const (
	DealActive    = "ACTIVE"
	DealCompleted = "COMPLETED"
	DealRefunded  = "REFUNDED"
	DealCancelled = "CANCELLED"
)

// Milestone status constants.
const (
	MilestonePending          = "PENDING"
	MilestoneSubmitted        = "SUBMITTED"
	MilestoneChangesRequested = "CHANGES_REQUESTED"
	MilestoneReleased         = "RELEASED"
	MilestoneRefunded         = "REFUNDED"
)

// Milestone represents one deliverable and payout tranche inside a deal.
type Milestone struct {
	Index       int
	Title       string
	AmountUgnot int64
	Status      string
	ProofURI    string
	Summary     string
	Feedback    string
	UpdatedAt   time.Time
}

// Deal holds an escrowed milestone agreement between a client and contributor.
type Deal struct {
	ID                uint64
	Title             string
	Client            address
	Contributor       address
	TotalUgnot        int64
	ReleasedUgnot     int64
	RefundedUgnot     int64
	Status            string
	CreatedAt         time.Time
	Deadline          time.Time
	ClientCancel      bool
	ContributorCancel bool
	Milestones        []*Milestone
}

var (
	nextDealID         uint64 = 1
	deals                     = make([]*Deal, 0)
	dealsByID                 = make(map[uint64]*Deal)
	totalLockedUgnot   int64
	totalReleasedUgnot int64
	totalRefundedUgnot int64
)

// CreateDeal locks exact ugnot funding matching the comma-separated milestone amounts.
func CreateDeal(
	cur realm,
	contributor address,
	title string,
	milestoneTitlesCSV string,
	milestoneAmountsCSV string,
	deadlineHours int64,
) uint64 {
	requireUserCall(cur)

	client := cur.Previous().Address()
	title = strings.TrimSpace(title)
	if title == "" {
		panic("deal title must not be empty")
	}
	if !contributor.IsValid() {
		panic("invalid contributor address")
	}
	if contributor == client {
		panic("contributor must differ from client")
	}
	if deadlineHours <= 0 || deadlineHours > MaxDeadlineHrs {
		panic("deadlineHours must be between 1 and 8760")
	}

	titles, amounts := parseMilestoneSchedule(milestoneTitlesCSV, milestoneAmountsCSV)
	var total int64
	milestones := make([]*Milestone, len(titles))
	now := time.Now()
	for i := 0; i < len(titles); i++ {
		total += amounts[i]
		milestones[i] = &Milestone{
			Index:       i,
			Title:       titles[i],
			AmountUgnot: amounts[i],
			Status:      MilestonePending,
			UpdatedAt:   now,
		}
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUgnot {
		panic("exactly ugnot funding must be sent")
	}
	if sent.AmountOf(DenomUgnot) != total {
		panic("sent ugnot does not match sum of milestone amounts")
	}

	id := nextDealID
	nextDealID++

	deal := &Deal{
		ID:          id,
		Title:       title,
		Client:      client,
		Contributor: contributor,
		TotalUgnot:  total,
		Status:      DealActive,
		CreatedAt:   now,
		Deadline:    now.Add(time.Duration(deadlineHours) * time.Hour),
		Milestones:  milestones,
	}

	deals = append(deals, deal)
	dealsByID[id] = deal
	totalLockedUgnot += total

	chain.Emit(
		"DealCreated",
		"dealId", strconv.FormatUint(id, 10),
		"client", client.String(),
		"contributor", contributor.String(),
		"totalUgnot", strconv.FormatInt(total, 10),
		"milestones", strconv.Itoa(len(milestones)),
	)

	return id
}

// SubmitMilestone attaches a deliverable proof URI and summary for client review.
func SubmitMilestone(cur realm, dealID uint64, milestoneIndex int, proofURI string, summary string) {
	requireUserCall(cur)

	deal := mustGetDeal(dealID)
	requireActiveDeal(deal)
	caller := cur.Previous().Address()
	if caller != deal.Contributor {
		panic("only contributor can submit milestone proof")
	}

	m := mustGetMilestone(deal, milestoneIndex)
	if m.Status != MilestonePending && m.Status != MilestoneChangesRequested {
		panic("milestone cannot be submitted in current state: " + m.Status)
	}

	proofURI = strings.TrimSpace(proofURI)
	summary = strings.TrimSpace(summary)
	if proofURI == "" {
		panic("proofURI must not be empty")
	}
	if summary == "" {
		panic("summary must not be empty")
	}

	m.ProofURI = proofURI
	m.Summary = summary
	m.Feedback = ""
	m.Status = MilestoneSubmitted
	m.UpdatedAt = time.Now()

	chain.Emit(
		"MilestoneSubmitted",
		"dealId", strconv.FormatUint(dealID, 10),
		"milestoneIndex", strconv.Itoa(milestoneIndex),
		"proofURI", proofURI,
	)
}

// RequestChanges allows the client to send a submitted milestone back with review feedback.
func RequestChanges(cur realm, dealID uint64, milestoneIndex int, feedback string) {
	requireUserCall(cur)

	deal := mustGetDeal(dealID)
	requireActiveDeal(deal)
	caller := cur.Previous().Address()
	if caller != deal.Client {
		panic("only client can request changes")
	}

	m := mustGetMilestone(deal, milestoneIndex)
	if m.Status != MilestoneSubmitted {
		panic("milestone must be submitted before requesting changes")
	}

	feedback = strings.TrimSpace(feedback)
	if feedback == "" {
		panic("feedback must not be empty")
	}

	m.Feedback = feedback
	m.Status = MilestoneChangesRequested
	m.UpdatedAt = time.Now()

	chain.Emit(
		"ChangesRequested",
		"dealId", strconv.FormatUint(dealID, 10),
		"milestoneIndex", strconv.Itoa(milestoneIndex),
	)
}

// ApproveMilestone marks the milestone released before sending its exact ugnot tranche to contributor.
func ApproveMilestone(cur realm, dealID uint64, milestoneIndex int) {
	requireUserCall(cur)

	deal := mustGetDeal(dealID)
	requireActiveDeal(deal)
	caller := cur.Previous().Address()
	if caller != deal.Client {
		panic("only client can approve milestone")
	}

	m := mustGetMilestone(deal, milestoneIndex)
	if m.Status != MilestoneSubmitted {
		panic("milestone must be submitted before approval")
	}

	// Checks-Effects-Interactions: update state before transferring coins.
	payout := m.AmountUgnot
	m.Status = MilestoneReleased
	m.UpdatedAt = time.Now()
	deal.ReleasedUgnot += payout
	totalLockedUgnot -= payout
	totalReleasedUgnot += payout

	if allMilestonesReleased(deal) {
		deal.Status = DealCompleted
	}

	sendUgnot(cur, deal.Contributor, payout)

	chain.Emit(
		"MilestoneReleased",
		"dealId", strconv.FormatUint(dealID, 10),
		"milestoneIndex", strconv.Itoa(milestoneIndex),
		"amountUgnot", strconv.FormatInt(payout, 10),
		"contributor", deal.Contributor.String(),
	)
}

// RefundExpired returns any unreleased ugnot balance to the client after the deal deadline passes.
func RefundExpired(cur realm, dealID uint64) {
	requireUserCall(cur)

	deal := mustGetDeal(dealID)
	requireActiveDeal(deal)
	caller := cur.Previous().Address()
	if caller != deal.Client {
		panic("only client can claim expired refund")
	}
	if !time.Now().After(deal.Deadline) {
		panic("deal deadline has not expired yet")
	}

	remaining := deal.RemainingUgnot()
	if remaining <= 0 {
		panic("no unreleased funds remain")
	}

	// Effects before interactions.
	deal.Status = DealRefunded
	deal.RefundedUgnot += remaining
	totalLockedUgnot -= remaining
	totalRefundedUgnot += remaining
	now := time.Now()
	for _, m := range deal.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneRefunded
			m.UpdatedAt = now
		}
	}

	sendUgnot(cur, deal.Client, remaining)

	chain.Emit(
		"DealRefunded",
		"dealId", strconv.FormatUint(dealID, 10),
		"amountUgnot", strconv.FormatInt(remaining, 10),
		"client", deal.Client.String(),
	)
}

// CancelMutual lets client and contributor agree to cancel and return unreleased funds to client.
func CancelMutual(cur realm, dealID uint64) {
	requireUserCall(cur)

	deal := mustGetDeal(dealID)
	requireActiveDeal(deal)
	caller := cur.Previous().Address()

	switch caller {
	case deal.Client:
		deal.ClientCancel = true
	case deal.Contributor:
		deal.ContributorCancel = true
	default:
		panic("only client or contributor can vote to cancel")
	}

	if !(deal.ClientCancel && deal.ContributorCancel) {
		chain.Emit(
			"CancelSignaled",
			"dealId", strconv.FormatUint(dealID, 10),
			"by", caller.String(),
		)
		return
	}

	remaining := deal.RemainingUgnot()
	deal.Status = DealCancelled
	if remaining > 0 {
		deal.RefundedUgnot += remaining
		totalLockedUgnot -= remaining
		totalRefundedUgnot += remaining
	}

	now := time.Now()
	for _, m := range deal.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneRefunded
			m.UpdatedAt = now
		}
	}

	if remaining > 0 {
		sendUgnot(cur, deal.Client, remaining)
	}

	chain.Emit(
		"DealCancelled",
		"dealId", strconv.FormatUint(dealID, 10),
		"refundedUgnot", strconv.FormatInt(remaining, 10),
	)
}

// RemainingUgnot returns the unreleased, unrefunded balance assigned to this deal.
func (d *Deal) RemainingUgnot() int64 {
	return d.TotalUgnot - d.ReleasedUgnot - d.RefundedUgnot
}

// GetDealSummary returns a formatted single-line summary for CLI/query inspection.
func GetDealSummary(dealID uint64) string {
	d := mustGetDeal(dealID)
	return "Deal #" + strconv.FormatUint(d.ID, 10) +
		" [" + d.Status + "] " + d.Title +
		" | total=" + strconv.FormatInt(d.TotalUgnot, 10) + "ugnot" +
		" | released=" + strconv.FormatInt(d.ReleasedUgnot, 10) + "ugnot" +
		" | remaining=" + strconv.FormatInt(d.RemainingUgnot(), 10) + "ugnot"
}

// Render builds the gnoweb markdown view for dashboard (""), metrics ("stats"), or deal ("<id>").
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	if path == "stats" {
		return renderStats()
	}

	idVal, err := strconv.ParseUint(path, 10, 64)
	if err != nil {
		return "# MilestoneVault\n\nUnknown path: `" + path + "`.\n\n[Back to Vault Home](/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault)"
	}

	deal, ok := dealsByID[idVal]
	if !ok {
		return "# MilestoneVault\n\nDeal #" + path + " not found.\n\n[Back to Vault Home](/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault)"
	}

	return renderDeal(deal)
}

func renderHome() string {
	var b strings.Builder
	activeCount, completedCount := countDealStates()

	b.WriteString("# MilestoneVault — Programmable Milestone Escrow on Gno.land\n\n")
	b.WriteString("Trustless milestone-gated escrow in `ugnot` with verifiable proof receipts, revision feedback loops, deadline refunds, and mutual cancellation.\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString("| Total Deals | " + strconv.Itoa(len(deals)) + " |\n")
	b.WriteString("| Active Deals | " + strconv.Itoa(activeCount) + " |\n")
	b.WriteString("| Completed Deals | " + strconv.Itoa(completedCount) + " |\n")
	b.WriteString("| Currently Locked | " + formatGnot(totalLockedUgnot) + " |\n")
	b.WriteString("| Total Released | " + formatGnot(totalReleasedUgnot) + " |\n")
	b.WriteString("| Total Refunded | " + formatGnot(totalRefundedUgnot) + " |\n\n")

	b.WriteString("## Active & Historical Deals\n\n")
	if len(deals) == 0 {
		b.WriteString("_No escrow deals created yet._\n\n")
	} else {
		b.WriteString("| ID | Title | Status | Progress | Escrowed | Released |\n|---|---|---|---|---|---|\n")
		for i := len(deals) - 1; i >= 0; i-- {
			d := deals[i]
			done, total := milestoneProgress(d)
			b.WriteString("| [#" + strconv.FormatUint(d.ID, 10) + "](/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault:" + strconv.FormatUint(d.ID, 10) + ") | ")
			b.WriteString(sanitizePipe(d.Title) + " | `" + d.Status + "` | ")
			b.WriteString(strconv.Itoa(done) + "/" + strconv.Itoa(total) + " | ")
			b.WriteString(formatGnot(d.TotalUgnot) + " | ")
			b.WriteString(formatGnot(d.ReleasedUgnot) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Quick CLI Interaction\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + RealmPath + "\" \\\n")
	b.WriteString("  -func CreateDeal -args \"<contributor_g1>\" -args \"Smart Contract Audit\" \\\n")
	b.WriteString("  -args \"Spec & Threat Model,Final Audit Report\" -args \"1000000,2000000\" -args \"168\" \\\n")
	b.WriteString("  -send \"3000000ugnot\" -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 <key>\n")
	b.WriteString("```\n\n")
	b.WriteString("View raw counters at [`stats`](/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault:stats).\n")
	return b.String()
}

func renderStats() string {
	activeCount, completedCount := countDealStates()
	var b strings.Builder
	b.WriteString("total_deals=" + strconv.Itoa(len(deals)) + "\n")
	b.WriteString("active_deals=" + strconv.Itoa(activeCount) + "\n")
	b.WriteString("completed_deals=" + strconv.Itoa(completedCount) + "\n")
	b.WriteString("locked_ugnot=" + strconv.FormatInt(totalLockedUgnot, 10) + "\n")
	b.WriteString("released_ugnot=" + strconv.FormatInt(totalReleasedUgnot, 10) + "\n")
	b.WriteString("refunded_ugnot=" + strconv.FormatInt(totalRefundedUgnot, 10) + "\n")
	return b.String()
}

func renderDeal(d *Deal) string {
	var b strings.Builder
	done, total := milestoneProgress(d)

	b.WriteString("# Deal #" + strconv.FormatUint(d.ID, 10) + ": " + d.Title + "\n\n")
	b.WriteString("[Back to Vault Home](/r/g1lv42fvnalsq3nxp0jzeznl8awn48sg3p04qncz/milestone_vault)\n\n")
	b.WriteString("- **Status:** `" + d.Status + "`\n")
	b.WriteString("- **Progress:** `" + progressBar(done, total) + "` (" + strconv.Itoa(done) + "/" + strconv.Itoa(total) + " milestones)\n")
	b.WriteString("- **Client:** `" + d.Client.String() + "`\n")
	b.WriteString("- **Contributor:** `" + d.Contributor.String() + "`\n")
	b.WriteString("- **Total Escrowed:** " + formatGnot(d.TotalUgnot) + "\n")
	b.WriteString("- **Released:** " + formatGnot(d.ReleasedUgnot) + "\n")
	b.WriteString("- **Remaining:** " + formatGnot(d.RemainingUgnot()) + "\n")
	b.WriteString("- **Deadline (UTC):** `" + d.Deadline.UTC().Format(time.RFC3339) + "`\n")
	b.WriteString("- **Cancel Votes:** client=" + boolStr(d.ClientCancel) + ", contributor=" + boolStr(d.ContributorCancel) + "\n\n")

	b.WriteString("## Milestone Schedule\n\n")
	b.WriteString("| # | Deliverable | Payout | Status | Proof / Note |\n|---|---|---|---|---|\n")
	for _, m := range d.Milestones {
		note := "-"
		if m.ProofURI != "" {
			note = sanitizePipe(m.Summary) + " (`" + sanitizePipe(m.ProofURI) + "`)"
		}
		if m.Feedback != "" {
			note += " — **Feedback:** " + sanitizePipe(m.Feedback)
		}
		b.WriteString("| " + strconv.Itoa(m.Index) + " | " + sanitizePipe(m.Title) + " | " + formatGnot(m.AmountUgnot) + " | `" + m.Status + "` | " + note + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func requireUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
}

func mustGetDeal(dealID uint64) *Deal {
	deal, ok := dealsByID[dealID]
	if !ok {
		panic("deal not found")
	}
	return deal
}

func requireActiveDeal(deal *Deal) {
	if deal.Status != DealActive {
		panic("deal is not active: " + deal.Status)
	}
}

func mustGetMilestone(deal *Deal, index int) *Milestone {
	if index < 0 || index >= len(deal.Milestones) {
		panic("milestone index out of range")
	}
	return deal.Milestones[index]
}

func parseMilestoneSchedule(titlesCSV string, amountsCSV string) ([]string, []int64) {
	rawTitles := strings.Split(titlesCSV, ",")
	rawAmounts := strings.Split(amountsCSV, ",")

	if len(rawTitles) == 0 || len(rawTitles) > MaxMilestones {
		panic("milestone count must be between 1 and 10")
	}
	if len(rawTitles) != len(rawAmounts) {
		panic("milestone titles and amounts length mismatch")
	}

	titles := make([]string, len(rawTitles))
	amounts := make([]int64, len(rawAmounts))
	for i := 0; i < len(rawTitles); i++ {
		t := strings.TrimSpace(rawTitles[i])
		if t == "" {
			panic("milestone title must not be empty")
		}
		aStr := strings.TrimSpace(rawAmounts[i])
		amt, err := strconv.ParseInt(aStr, 10, 64)
		if err != nil || amt <= 0 {
			panic("each milestone amount must be a positive integer in ugnot")
		}
		titles[i] = t
		amounts[i] = amt
	}
	return titles, amounts
}

func sendUgnot(cur realm, recipient address, amountUgnot int64) {
	if amountUgnot <= 0 {
		panic("transfer amount must be positive")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	coins := chain.Coins{chain.NewCoin(DenomUgnot, amountUgnot)}
	banker_.SendCoins(cur.Address(), recipient, coins)
}

func allMilestonesReleased(deal *Deal) bool {
	for _, m := range deal.Milestones {
		if m.Status != MilestoneReleased {
			return false
		}
	}
	return true
}

func milestoneProgress(d *Deal) (int, int) {
	done := 0
	for _, m := range d.Milestones {
		if m.Status == MilestoneReleased {
			done++
		}
	}
	return done, len(d.Milestones)
}

func countDealStates() (int, int) {
	active := 0
	completed := 0
	for _, d := range deals {
		if d.Status == DealActive {
			active++
		} else if d.Status == DealCompleted {
			completed++
		}
	}
	return active, completed
}

func progressBar(done int, total int) string {
	if total <= 0 {
		return "[----------]"
	}
	width := 10
	filled := (done * width) / total
	var b strings.Builder
	b.WriteString("[")
	for i := 0; i < width; i++ {
		if i < filled {
			b.WriteString("#")
		} else {
			b.WriteString("-")
		}
	}
	b.WriteString("]")
	return b.String()
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT (" + strconv.FormatInt(ugnot, 10) + " ugnot)"
}

func sanitizePipe(s string) string {
	return strings.ReplaceAll(s, "|", "/")
}

func boolStr(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}
