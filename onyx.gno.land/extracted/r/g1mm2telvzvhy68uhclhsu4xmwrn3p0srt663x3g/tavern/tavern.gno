// Package tavern implements the Tavern Bounty Board, a Gno.land realm for
// the Gnome Tavern hackathon (DoraHacks x Gno.land, Dec 2026).
//
// Anyone can post a task and lock GNOT in escrow in the realm. Any hunter
// can submit work (a proof link/note). The poster approves one submission
// and the realm releases the escrow to that hunter, rejects submissions
// that do not qualify, or cancels the bounty for a full refund while it
// is still open.
//
// Design notes (Gno v1.8 API, following the patterns used by live Onyx
// escrow realms):
//   - Native GNOT only in v1, no GRC20 token. Min bounty 1 GNOT.
//   - Caller identity comes ONLY from cur.Previous().Address(), never
//     from an address parameter (an address parameter is attacker
//     controlled). The one address parameter, ApproveSubmission's hunter,
//     only selects among submissions that hunter actually made.
//   - Payable entry (PostBounty) requires a direct user call and reads
//     the exact sent coins with unsafe.OriginSend(), then checks the
//     realm's bank balance really covers the escrow it accounts for.
//   - Payouts go through a BankerTypeRealmSend banker scoped to this
//     realm. Balances are read with GetCoin (single denom).
//   - Guard failures panic. Returning an error does NOT revert state
//     in Gno, so a failed guard must abort the transaction.
//   - Money movement is split from validation: the unexported
//     postBounty/approveSubmission/cancelBounty functions validate and
//     update state and return the payout (if any); the exported
//     wrappers do the banker send. That keeps the whole state machine
//     unit-testable without a bank in the test VM.
//   - Multiple hunters may submit on one bounty (no claim lock); the
//     poster approves exactly one submission, then the bounty is paid.
//   - Storage is flat slices (bounties + submissions), no nested
//     slices, to keep realm state simple and cheap to deploy.
package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denomUGNOT = "ugnot"
	// minBounty is 1 GNOT, in ugnot.
	minBounty = int64(1000000)
	maxTitle  = 120
	maxDesc   = 1000
	maxProof  = 500
	// Expiry is measured in blocks. A bounty must live at least
	// minExpiryBlocks and at most maxExpiryBlocks after posting.
	minExpiryBlocks = int64(100)
	maxExpiryBlocks = int64(1000000)
)

const (
	statusOpen      = "open"
	statusSubmitted = "submitted"
	statusPaid      = "paid"
	statusCancelled = "cancelled"
	statusExpired   = "expired"
)

// Bounty is one posted task with GNOT locked in escrow.
type Bounty struct {
	ID          uint64
	Poster      address
	Title       string
	Description string
	Amount      int64 // ugnot escrowed
	Status      string
	ExpiresAt   int64 // block height at/after which anyone may expire it
}

// Submission is one hunter's proof of work for a bounty.
type Submission struct {
	BountyID uint64
	Hunter   address
	Proof    string
}

var (
	bounties      []Bounty
	submissions   []Submission
	nextBountyID  uint64 = 1
	totalEscrowed int64
)

func bountyIndex(id uint64) int {
	for i := range bounties {
		if bounties[i].ID == id {
			return i
		}
	}
	return -1
}

func mustBounty(id uint64) *Bounty {
	i := bountyIndex(id)
	if i < 0 {
		panic("tavern: bounty not found")
	}
	return &bounties[i]
}

func submissionIndex(bountyID uint64, hunter address) int {
	for i := range submissions {
		if submissions[i].BountyID == bountyID && submissions[i].Hunter == hunter {
			return i
		}
	}
	return -1
}

func submissionCount(bountyID uint64) int {
	n := 0
	for i := range submissions {
		if submissions[i].BountyID == bountyID {
			n++
		}
	}
	return n
}

// currentHeight is the chain's block height, the realm's clock.
func currentHeight() int64 {
	return runtime.ChainHeight()
}

// expired reports whether a bounty has reached its expiry height.
func expired(b *Bounty, now int64) bool {
	return now >= b.ExpiresAt
}

// postBounty records a new bounty. Payment and caller checks happen in
// the exported PostBounty wrapper. durationBlocks is how many blocks the
// bounty stays open; now is the current block height (testable).
func postBounty(caller address, amount int64, title, description string, durationBlocks, now int64) uint64 {
	if amount < minBounty {
		panic("tavern: bounty must be at least 1 GNOT (1000000 ugnot)")
	}
	if len(title) == 0 || len(title) > maxTitle {
		panic("tavern: title must be 1-120 characters")
	}
	if len(description) > maxDesc {
		panic("tavern: description must be at most 1000 characters")
	}
	if durationBlocks < minExpiryBlocks || durationBlocks > maxExpiryBlocks {
		panic("tavern: bounty must live 100-1000000 blocks")
	}
	id := nextBountyID
	nextBountyID++
	bounties = append(bounties, Bounty{
		ID:          id,
		Poster:      caller,
		Title:       title,
		Description: description,
		Amount:      amount,
		Status:      statusOpen,
		ExpiresAt:   now + durationBlocks,
	})
	totalEscrowed += amount
	return id
}

// PostBounty creates a bounty, escrowing the ugnot sent with the call.
// Call with: gnokey maketx call -pkgpath <realm> -func PostBounty
// -send <amount>ugnot -args <title> -args <description> -args <durationBlocks>
func PostBounty(cur realm, title, description string, durationBlocks int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("tavern: direct user call required")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denomUGNOT || sent[0].Amount < minBounty {
		panic("tavern: send exactly ugnot, at least 1000000 ugnot (1 GNOT)")
	}
	amount := sent[0].Amount
	// The realm's bank balance must really hold the escrow we account for.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), denomUGNOT) < totalEscrowed+amount {
		panic("tavern: realm bank balance does not cover escrow")
	}
	return postBounty(cur.Previous().Address(), amount, title, description, durationBlocks, currentHeight())
}

// submitWork records one hunter's proof of work for an open bounty.
func submitWork(caller address, id uint64, proof string, now int64) {
	b := mustBounty(id)
	if b.Status != statusOpen && b.Status != statusSubmitted {
		panic("tavern: bounty is not open for submissions")
	}
	if expired(b, now) {
		panic("tavern: bounty expired, call ExpireBounty for a refund")
	}
	if caller == b.Poster {
		panic("tavern: poster cannot submit work on their own bounty")
	}
	if len(proof) == 0 || len(proof) > maxProof {
		panic("tavern: proof must be 1-500 characters")
	}
	if submissionIndex(id, caller) >= 0 {
		panic("tavern: you already submitted work for this bounty")
	}
	submissions = append(submissions, Submission{BountyID: id, Hunter: caller, Proof: proof})
	b.Status = statusSubmitted
}

// SubmitWork lets any hunter (except the poster) submit proof of work.
func SubmitWork(cur realm, id uint64, proof string) {
	submitWork(cur.Previous().Address(), id, proof, currentHeight())
}

// approveSubmission validates an approval and returns the payout.
// The exported ApproveSubmission wrapper performs the bank send.
func approveSubmission(caller address, id uint64, hunter address, now int64) (address, int64) {
	b := mustBounty(id)
	if caller != b.Poster {
		panic("tavern: only the poster can approve")
	}
	if b.Status != statusSubmitted {
		panic("tavern: no submission to approve")
	}
	if expired(b, now) {
		panic("tavern: bounty expired, call ExpireBounty for a refund")
	}
	if submissionIndex(id, hunter) < 0 {
		panic("tavern: hunter has no submission for this bounty")
	}
	amount := b.Amount
	b.Status = statusPaid
	totalEscrowed -= amount
	return hunter, amount
}

// ApproveSubmission releases the escrow to the approved hunter.
func ApproveSubmission(cur realm, id uint64, hunter address) {
	to, amount := approveSubmission(cur.Previous().Address(), id, hunter, currentHeight())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// rejectSubmission removes one hunter's submission. If none remain the
// bounty reopens for new submissions.
func rejectSubmission(caller address, id uint64, hunter address, now int64) {
	b := mustBounty(id)
	if caller != b.Poster {
		panic("tavern: only the poster can reject")
	}
	if b.Status != statusSubmitted {
		panic("tavern: no submission to reject")
	}
	if expired(b, now) {
		panic("tavern: bounty expired, call ExpireBounty for a refund")
	}
	i := submissionIndex(id, hunter)
	if i < 0 {
		panic("tavern: hunter has no submission for this bounty")
	}
	submissions = append(submissions[:i], submissions[i+1:]...)
	if submissionCount(id) == 0 {
		b.Status = statusOpen
	}
}

// RejectSubmission lets the poster reject one submission.
func RejectSubmission(cur realm, id uint64, hunter address) {
	rejectSubmission(cur.Previous().Address(), id, hunter, currentHeight())
}

// cancelBounty validates a cancellation and returns the refund.
// The exported CancelBounty wrapper performs the bank send.
func cancelBounty(caller address, id uint64, now int64) (address, int64) {
	b := mustBounty(id)
	if caller != b.Poster {
		panic("tavern: only the poster can cancel")
	}
	if b.Status == statusPaid || b.Status == statusCancelled || b.Status == statusExpired {
		panic("tavern: bounty already closed")
	}
	if expired(b, now) {
		panic("tavern: bounty expired, call ExpireBounty for a refund")
	}
	amount := b.Amount
	b.Status = statusCancelled
	totalEscrowed -= amount
	return b.Poster, amount
}

// CancelBounty refunds the full escrow to the poster while the bounty
// is still open (no approved submission yet).
func CancelBounty(cur realm, id uint64) {
	to, amount := cancelBounty(cur.Previous().Address(), id, currentHeight())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// expireBounty validates an expiry refund and returns it. Anyone may
// call it once the bounty has expired and is still unfinished; the
// poster gets the full escrow back. The exported ExpireBounty wrapper
// performs the bank send.
func expireBounty(caller address, id uint64, now int64) (address, int64) {
	b := mustBounty(id)
	if b.Status != statusOpen && b.Status != statusSubmitted {
		panic("tavern: bounty already closed")
	}
	if !expired(b, now) {
		panic("tavern: bounty has not expired yet")
	}
	amount := b.Amount
	b.Status = statusExpired
	totalEscrowed -= amount
	return b.Poster, amount
}

// ExpireBounty refunds an expired, unfinished bounty to its poster.
// Anyone can call it — that is the point: no escrow is ever stuck
// because the poster went quiet.
func ExpireBounty(cur realm, id uint64) {
	to, amount := expireBounty(cur.Previous().Address(), id, currentHeight())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// BountyCount returns how many bounties have ever been posted.
func BountyCount() uint64 {
	return uint64(len(bounties))
}

// EscrowTotal returns the ugnot currently locked for unfinished bounties.
func EscrowTotal() int64 {
	return totalEscrowed
}

// GetBounty returns one bounty as a pipe-delimited line:
// id|poster|status|amount-ugnot|submission-count|title|expires-at-block
func GetBounty(id uint64) string {
	b := mustBounty(id)
	return strconv.FormatUint(b.ID, 10) + "|" + b.Poster.String() + "|" + b.Status + "|" +
		strconv.FormatInt(b.Amount, 10) + "|" + strconv.Itoa(submissionCount(id)) + "|" + b.Title +
		"|" + strconv.FormatInt(b.ExpiresAt, 10)
}

// ListBounties returns every bounty, one pipe-delimited line each.
func ListBounties() string {
	if len(bounties) == 0 {
		return "No bounties yet. Post the first one!"
	}
	lines := make([]string, 0, len(bounties))
	for i := range bounties {
		lines = append(lines, GetBounty(bounties[i].ID))
	}
	return strings.Join(lines, "\n")
}

// GetSubmissions returns the submissions for a bounty, one per line:
// hunter-address|proof
func GetSubmissions(id uint64) string {
	mustBounty(id)
	lines := make([]string, 0)
	for i := range submissions {
		if submissions[i].BountyID == id {
			lines = append(lines, submissions[i].Hunter.String()+"|"+submissions[i].Proof)
		}
	}
	if len(lines) == 0 {
		return "No submissions yet."
	}
	return strings.Join(lines, "\n")
}

// sanitizeInline strips Markdown metacharacters and newlines from a
// user-supplied string before it is rendered into Markdown. Render()
// output is attacker-influenced (bounty titles are free-form), so raw
// titles must never reach the Markdown verbatim.
func sanitizeInline(s string) string {
	b := []byte(s)
	for i := range b {
		switch b[i] {
		case '[', ']', '(', ')', '#', '*', '_', '`', '~', '<', '>', '|', '\n', '\r', '\t':
			b[i] = ' '
		}
	}
	return string(b)
}

// Render returns the board as Markdown for gnoweb.
func Render(_ string) string {
	s := "# Tavern Bounty Board\n\n"
	s += "Post a task, lock GNOT in escrow, and pay only when the work is approved.\n\n"
	s += "Every bounty has an expiry block: if it is still unfinished at expiry, anyone can call ExpireBounty and the escrow goes back to the poster. No escrow is ever stuck.\n\n"
	s += "## Open bounties\n\n"
	open := 0
	for i := range bounties {
		b := &bounties[i]
		if b.Status == statusOpen || b.Status == statusSubmitted {
			open++
			s += "- **#" + strconv.FormatUint(b.ID, 10) + " " + sanitizeInline(b.Title) + "** — " +
				strconv.FormatInt(b.Amount, 10) + " ugnot — " + b.Status + " (" +
				strconv.Itoa(submissionCount(b.ID)) + " submissions) — expires at block " +
				strconv.FormatInt(b.ExpiresAt, 10) + "\n"
		}
	}
	if open == 0 {
		s += "_No open bounties right now._\n"
	}
	s += "\nTotal escrowed: " + strconv.FormatInt(totalEscrowed, 10) + " ugnot\n"
	return s
}
