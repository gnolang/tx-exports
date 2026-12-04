package escrowv3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	maxMilestones   = 50
	statusPending   = "pending"
	statusFunded    = "funded"
	statusSubmitted = "work_submitted"
	statusApproved  = "approved"
	statusDisputed  = "disputed"
	statusReleased  = "released"
	statusRefunded  = "refunded"
)

type Milestone struct {
	Title               string
	Amount              int64
	Status              string
	EvidenceHash        string
	DisputeReason       string
	DisputeOpenedBy     address
	DisputeEvidenceHash string
	Resolution          string
	ResolutionHash      string
	ResolvedBy          address
}

type Escrow struct {
	ID          int
	Client      address
	Freelancer  address
	Resolver    address
	Title       string
	Description string
	Accepted    bool
	Milestones  []Milestone
}

var (
	nextID  int
	escrows = map[int]*Escrow{}
)

// CreateEscrow registers a project and its ordered GNOT milestones.
func CreateEscrow(cur realm, freelancer address, resolver address, title string, description string, milestoneTitles []string, amounts []int64) int {
	return createEscrow(cur, freelancer, resolver, title, description, milestoneTitles, amounts)
}

// CreateEscrowFromStrings is the wallet-callable entry point. Gno MsgCall
// currently supports scalar arguments, so milestone titles and ugnot amounts
// are encoded as pipe- and comma-delimited strings respectively.
func CreateEscrowFromStrings(cur realm, freelancer string, resolver string, title string, description string, milestoneTitles string, amounts string) int {
	titles := strings.Split(milestoneTitles, "|")
	amountParts := strings.Split(amounts, ",")
	if len(titles) == 0 || len(titles) != len(amountParts) {
		panic("milestone titles and amounts must have matching entries")
	}
	parsedAmounts := make([]int64, len(amountParts))
	for i, amountPart := range amountParts {
		amount, err := strconv.ParseInt(amountPart, 10, 64)
		if err != nil || strconv.FormatInt(amount, 10) != amountPart {
			panic("milestone amounts must be canonical positive int64 values")
		}
		parsedAmounts[i] = amount
	}
	for _, milestoneTitle := range titles {
		if strings.Contains(milestoneTitle, "|") {
			panic("milestone titles cannot contain the pipe separator")
		}
	}
	return createEscrow(cur, address(freelancer), address(resolver), title, description, titles, parsedAmounts)
}

func createEscrow(cur realm, freelancer address, resolver address, title string, description string, milestoneTitles []string, amounts []int64) int {
	requireDirectWallet(cur)
	client := cur.Previous().Address()
	if freelancer == client || resolver == client || resolver == freelancer {
		panic("client, freelancer, and resolver must differ")
	}
	if title == "" || len(title) > 160 || !isPlainText(title) {
		panic("title must be 1-160 characters")
	}
	if len(description) > 4000 || !isPlainText(description) {
		panic("description must be plain text and at most 4000 characters")
	}
	if len(milestoneTitles) == 0 || len(milestoneTitles) > maxMilestones || len(milestoneTitles) != len(amounts) {
		panic("milestones must contain 1-50 matching titles and amounts")
	}

	milestones := make([]Milestone, len(amounts))
	for i, amount := range amounts {
		if amount <= 0 || milestoneTitles[i] == "" || len(milestoneTitles[i]) > 160 || strings.Contains(milestoneTitles[i], "|") || !isPlainText(milestoneTitles[i]) {
			panic("each milestone needs a title and positive amount")
		}
		milestones[i] = Milestone{
			Title:  milestoneTitles[i],
			Amount: amount,
			Status: statusPending,
		}
	}

	nextID++
	escrows[nextID] = &Escrow{
		ID:          nextID,
		Client:      client,
		Freelancer:  freelancer,
		Resolver:    resolver,
		Title:       title,
		Description: description,
		Milestones:  milestones,
	}
	return nextID
}

// AcceptEscrow lets the freelancer accept the project terms and named resolver
// before the client can lock any milestone funds.
func AcceptEscrow(cur realm, escrowID int) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	if cur.Previous().Address() != escrow.Freelancer {
		panic("only the freelancer can accept this escrow")
	}
	if escrow.Accepted {
		panic("escrow has already been accepted")
	}
	escrow.Accepted = true
}

// FundMilestone locks exactly one milestone's amount in this realm.
// OriginSend is trusted only with the direct-user-call guard below.
func FundMilestone(cur realm, escrowID int, milestoneID int) {
	requireDirectWallet(cur)
	caller := cur.Previous()
	escrow := mustGet(escrowID)
	if caller.Address() != escrow.Client {
		panic("only the client can fund this escrow")
	}
	if !escrow.Accepted {
		panic("freelancer must accept the project before funding")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusPending {
		panic("milestone is not awaiting funding")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != milestone.Amount {
		panic("attach exactly the milestone amount in ugnot")
	}
	milestone.Status = statusFunded
}

// SubmitWork records a content hash for the freelancer's completed work.
func SubmitWork(cur realm, escrowID int, milestoneID int, evidenceHash string) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	if cur.Previous().Address() != escrow.Freelancer {
		panic("only the freelancer can submit work")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusFunded {
		panic("milestone must be funded before work submission")
	}
	if !isSHA256Hex(evidenceHash) {
		panic("evidence hash must be 64 hexadecimal characters")
	}
	milestone.EvidenceHash = evidenceHash
	milestone.Status = statusSubmitted
}

// ApproveMilestone lets the client accept submitted work.
func ApproveMilestone(cur realm, escrowID int, milestoneID int) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	if cur.Previous().Address() != escrow.Client {
		panic("only the client can approve work")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusSubmitted {
		panic("work must be submitted before approval")
	}
	milestone.Status = statusApproved
}

// OpenDispute locks a funded milestone for resolver review and records the
// opener's reason plus a hash of the supporting evidence.
func OpenDispute(cur realm, escrowID int, milestoneID int, reason string, evidenceHash string) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	caller := cur.Previous().Address()
	if caller != escrow.Client && caller != escrow.Freelancer {
		panic("only a project participant can open a dispute")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusFunded && milestone.Status != statusSubmitted && milestone.Status != statusApproved {
		panic("milestone is not eligible for dispute")
	}
	if reason == "" || len(reason) > 2000 || !isPlainText(reason) {
		panic("dispute reason must be plain text and at most 2000 characters")
	}
	if !isSHA256Hex(evidenceHash) {
		panic("dispute evidence hash must be 64 hexadecimal characters")
	}
	milestone.DisputeReason = reason
	milestone.DisputeOpenedBy = caller
	milestone.DisputeEvidenceHash = evidenceHash
	milestone.Status = statusDisputed
}

// ResolveDispute lets the project's configured resolver decide whether the
// disputed milestone is paid to the freelancer or refunded to the client.
func ResolveDispute(cur realm, escrowID int, milestoneID int, decision string, resolutionHash string) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	if cur.Previous().Address() != escrow.Resolver {
		panic("only the configured resolver can resolve this dispute")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusDisputed {
		panic("milestone has no open dispute")
	}
	if decision != "release" && decision != "refund" {
		panic("decision must be release or refund")
	}
	if !isSHA256Hex(resolutionHash) {
		panic("resolution evidence hash must be 64 hexadecimal characters")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("resolution calls do not accept payment")
	}
	recipient := escrow.Freelancer
	if decision == "refund" {
		recipient = escrow.Client
		milestone.Status = statusRefunded
	} else {
		milestone.Status = statusReleased
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		recipient,
		chain.Coins{{Denom: "ugnot", Amount: milestone.Amount}},
	)
	milestone.Resolution = decision
	milestone.ResolutionHash = resolutionHash
	milestone.ResolvedBy = cur.Previous().Address()
}

// ReleaseMilestone pays an approved milestone to its freelancer.
func ReleaseMilestone(cur realm, escrowID int, milestoneID int) {
	requireDirectWallet(cur)
	escrow := mustGet(escrowID)
	caller := cur.Previous().Address()
	if caller != escrow.Client && caller != escrow.Freelancer {
		panic("only a project participant can release funds")
	}
	milestone := mustMilestone(escrow, milestoneID)
	if milestone.Status != statusApproved {
		panic("milestone must be approved before release")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("release calls do not accept payment")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		escrow.Freelancer,
		chain.Coins{{Denom: "ugnot", Amount: milestone.Amount}},
	)
	milestone.Status = statusReleased
}

// Render exposes a read-only summary through the realm page and RPC qrender.
func Render(path string) string {
	if path == "" {
		result := "Payhuru Gno escrow (GNOT)\n"
		for id := 1; id <= nextID; id++ {
			escrow := escrows[id]
			if escrow != nil {
				result += "#" + strconv.Itoa(id) + " " + escrow.Title + "\n"
				result += "Client: " + escrow.Client.String() + "\n"
				result += "Freelancer: " + escrow.Freelancer.String() + "\n"
			}
		}
		return result
	}

	id, err := strconv.Atoi(path)
	if err != nil {
		return "404"
	}
	escrow := escrows[id]
	if escrow == nil {
		return "404"
	}
	result := escrow.Title + "\n" + escrow.Description + "\n"
	result += "Client: " + escrow.Client.String() + "\n"
	result += "Freelancer: " + escrow.Freelancer.String() + "\n"
	result += "Resolver: " + escrow.Resolver.String() + "\n"
	if !escrow.Accepted {
		result += "Freelancer acceptance: awaiting\n"
	} else {
		result += "Freelancer acceptance: accepted\n"
	}
	for i, milestone := range escrow.Milestones {
		result += strconv.Itoa(i+1) + ". " + milestone.Title + " — " + strconv.FormatInt(milestone.Amount, 10) + " ugnot — " + milestone.Status
		if milestone.EvidenceHash != "" {
			result += " — evidence sha256:" + milestone.EvidenceHash
		}
		if milestone.Status == statusDisputed {
			result += " — dispute by " + addressShort(milestone.DisputeOpenedBy) + ": " + milestone.DisputeReason + " — evidence sha256:" + milestone.DisputeEvidenceHash
		}
		if milestone.Resolution != "" {
			result += " — resolution: " + milestone.Resolution + " by " + addressShort(milestone.ResolvedBy) + " — sha256:" + milestone.ResolutionHash
		}
		result += "\n"
	}
	return result
}

func mustGet(id int) *Escrow {
	escrow := escrows[id]
	if escrow == nil {
		panic("unknown escrow")
	}
	return escrow
}

func requireDirectWallet(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("action requires a direct wallet call")
	}
}

func mustMilestone(escrow *Escrow, milestoneID int) *Milestone {
	if milestoneID < 0 || milestoneID >= len(escrow.Milestones) {
		panic("unknown milestone")
	}
	return &escrow.Milestones[milestoneID]
}

func isSHA256Hex(value string) bool {
	if len(value) != 64 {
		return false
	}
	for _, char := range value {
		if !((char >= '0' && char <= '9') || (char >= 'a' && char <= 'f') || (char >= 'A' && char <= 'F')) {
			return false
		}
	}
	return true
}

func isPlainText(value string) bool {
	for _, char := range value {
		if char == '<' || char == '>' {
			return false
		}
	}
	return true
}

func addressShort(value address) string {
	text := value.String()
	if len(text) <= 12 {
		return text
	}
	return text[:6] + "..." + text[len(text)-4:]
}
