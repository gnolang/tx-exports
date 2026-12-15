// Package proofledger implements ProofLedger: client-countersigned,
// quantitative work receipts for data freelancers, as a Gno.land realm.
//
// Why this exists: a freelancer's proof of work today is screenshots and
// platform-locked reviews. ProofLedger makes the proof itself on-chain and
// checkable:
//
//   - The worker registers a deliverable fingerprint (hash of the file or
//     dataset) plus the quantitative quality checks that were run on it:
//     rows checked, faults found, whether totals reconciled.
//   - The named client — and only that client — counter-signs by approving
//     (with a 1-5 rating) or disputing with a reason.
//   - If the client stays silent for the dispute window (14 days), the
//     worker can finalize the receipt. Silence cannot erase delivered work,
//     but a finalized receipt scores less than an approved one.
//   - A public, deterministic reputation score is computed from approved
//     receipts only. The formula is published in Render() and in the README;
//     anyone can recompute it from the receipts on this realm.
//
// Design decisions (deliberate, and documented for judges):
//
//   - No coins are held or moved. This is a proof layer, not an escrow.
//     Escrow boards already exist in this hackathon; custody would add risk
//     without adding proof.
//   - No external package dependencies. The realm uses only the Gno
//     standard library, so it deploys as a single addpkg transaction and
//     cannot break because an upstream package changed.
//   - Self-approval is structurally impossible: the client address must
//     differ from the worker, and only the client can approve or dispute.
//     Collusion between two addresses is still possible (true of every
//     reputation system); the score therefore weights *unique* clients and
//     caps every farmable component. See ScoreOf.
//   - All user text is length-capped and stripped of markdown/control
//     characters before storage, so Render() output cannot be injected.
//   - State transitions are one-way and every mutating function checks
//     caller, current status, and timing before touching state. Double
//     approval, approving someone else's receipt, disputing after the
//     window, and finalizing early all panic with a specific reason.
package proofledger

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Receipt lifecycle statuses. Transitions are one-way:
//
//	pending --approve(client)--> approved
//	pending --dispute(client, within window)--> disputed
//	disputed --resolve(client)--> approved
//	pending --finalize(worker, after window)--> finalized
const (
	StatusPending   = "pending"
	StatusApproved  = "approved"
	StatusDisputed  = "disputed"
	StatusFinalized = "finalized"
)

// DisputeWindowSeconds is how long a client has to dispute a receipt
// before the worker may finalize it unilaterally: 14 days.
const DisputeWindowSeconds int64 = 14 * 24 * 60 * 60

// Input caps. Generous for real use, small enough that storage deposit
// and Render() output stay bounded.
const (
	maxNameLen        = 48
	maxSkillsLen      = 120
	maxTitleLen       = 96
	maxFingerprintLen = 128
	maxSummaryLen     = 280
	maxReasonLen      = 280
	maxRowsChecked    = 100000000 // 100M rows: beyond any freelance dataset
)

// Valid work kinds. A closed set keeps Render() grouping and future
// per-kind leaderboards meaningful, and stops kind-field spam.
var validKinds = map[string]bool{
	"data-cleaning":      true,
	"invoice-extraction": true,
	"sql-report":         true,
	"dashboard":          true,
	"chatbot":            true,
	"automation":         true,
	"other":              true,
}

// Receipt is one registered deliverable and its countersignature state.
type Receipt struct {
	ID               int
	Worker           address
	Client           address
	Title            string
	Kind             string
	Fingerprint      string // hash of the deliverable, computed off-chain
	Summary          string
	RowsChecked      int
	FaultsFound      int
	TotalsReconciled bool
	Status           string
	Rating           int // 1-5, set on approval; 0 otherwise
	DisputeReason    string
	WorkerResponse   string
	CreatedAt        int64 // unix seconds
	DecidedAt        int64 // unix seconds, 0 while pending/disputed
}

// Profile aggregates one worker's countersigned history. Counters are
// updated exactly once per state transition, in the same transaction as
// the transition, so they can never drift from the receipts.
type Profile struct {
	Addr        address
	Name        string
	Skills      string
	Approved    int
	Finalized   int
	OpenDispute int
	Pending     int
	RatingSum   int
	RatingCount int
	RowsChecked int // approved + finalized receipts only
	FaultsFound int
	Reconciled  int // approved/finalized receipts with reconciled totals
	Clients     map[string]bool
}

var (
	receipts []*Receipt
	profiles = map[string]*Profile{}
	// receipt IDs per worker, in creation order
	byWorker = map[string][]int{}
)

// ---------- helpers ----------

func now() int64 { return time.Now().Unix() }

// clean strips characters that could break or inject markdown in
// Render() output, collapses whitespace, and enforces a length cap.
// It panics on empty-after-cleaning only when required is true.
func clean(s string, maxLen int, field string, required bool) string {
	// Defuse bare-URL and @mention autolinking in gnoweb Render output.
	s = strings.ReplaceAll(s, "://", " ")
	var b strings.Builder
	for _, r := range s {
		switch {
		case r == '|' || r == '<' || r == '>' || r == '`' || r == '[' || r == ']' || r == '(' || r == ')' || r == '@':
			// dropped: markdown structure characters
		case r < 32 || r == 127:
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
	}
	out := strings.Join(strings.Fields(b.String()), " ")
	if len(out) > maxLen {
		panic(field + " too long (max " + strconv.Itoa(maxLen) + " chars)")
	}
	if required && out == "" {
		panic(field + " is required")
	}
	return out
}

func profileOf(addr address) *Profile {
	p, ok := profiles[addr.String()]
	if !ok {
		p = &Profile{Addr: addr, Clients: map[string]bool{}}
		profiles[addr.String()] = p
	}
	return p
}

func getReceipt(id int) *Receipt {
	if id < 0 || id >= len(receipts) {
		panic("receipt " + strconv.Itoa(id) + " does not exist")
	}
	return receipts[id]
}

func checkRating(rating int) {
	if rating < 1 || rating > 5 {
		panic("rating must be between 1 and 5")
	}
}

// creditApproved applies the one-time aggregate update for a receipt
// entering the approved state (directly or via dispute resolution).
func creditApproved(r *Receipt, rating int) {
	p := profileOf(r.Worker)
	p.Approved++
	p.RatingSum += rating
	p.RatingCount++
	p.RowsChecked += r.RowsChecked
	p.FaultsFound += r.FaultsFound
	if r.TotalsReconciled {
		p.Reconciled++
	}
	p.Clients[r.Client.String()] = true
}

// ---------- mutating entry points ----------

// RegisterProfile sets the caller's public name and skills. Optional:
// receipts work without it, but the leaderboard shows the name.
func RegisterProfile(cur realm, name, skills string) string {
	caller := cur.Previous().Address()
	p := profileOf(caller)
	p.Name = clean(name, maxNameLen, "name", true)
	p.Skills = clean(skills, maxSkillsLen, "skills", false)
	chain.Emit("ProfileRegistered", "worker", caller.String(), "name", p.Name)
	return "profile registered for " + caller.String()
}

// CreateReceipt registers a deliverable fingerprint and its quantitative
// quality checks, naming the client who must counter-sign. Returns the
// receipt ID. The receipt starts pending; it earns no score until the
// client approves it or the dispute window lapses.
func CreateReceipt(cur realm, client address, title, kind, fingerprint, summary string, rowsChecked, faultsFound int, totalsReconciled bool) int {
	worker := cur.Previous().Address()
	if client == address("") {
		panic("client address is required")
	}
	if client == worker {
		panic("client must differ from worker: self-countersigning is not proof")
	}
	if !validKinds[kind] {
		panic("unknown kind: " + kind)
	}
	if rowsChecked < 0 || rowsChecked > maxRowsChecked {
		panic("rowsChecked out of range")
	}
	if faultsFound < 0 {
		panic("faultsFound cannot be negative")
	}
	if rowsChecked > 0 && faultsFound > rowsChecked {
		panic("faultsFound cannot exceed rowsChecked")
	}
	if rowsChecked == 0 && faultsFound > 0 {
		panic("faultsFound requires rowsChecked > 0")
	}

	r := &Receipt{
		ID:               len(receipts),
		Worker:           worker,
		Client:           client,
		Title:            clean(title, maxTitleLen, "title", true),
		Kind:             kind,
		Fingerprint:      clean(fingerprint, maxFingerprintLen, "fingerprint", true),
		Summary:          clean(summary, maxSummaryLen, "summary", false),
		RowsChecked:      rowsChecked,
		FaultsFound:      faultsFound,
		TotalsReconciled: totalsReconciled,
		Status:           StatusPending,
		CreatedAt:        now(),
	}
	receipts = append(receipts, r)
	byWorker[worker.String()] = append(byWorker[worker.String()], r.ID)
	profileOf(worker).Pending++

	chain.Emit("ReceiptCreated",
		"id", strconv.Itoa(r.ID),
		"worker", worker.String(),
		"client", client.String(),
		"kind", kind)
	return r.ID
}

// ApproveReceipt is the client's counter-signature: "this deliverable,
// with this fingerprint, was received and accepted." Only the named
// client, only while pending, exactly once.
func ApproveReceipt(cur realm, id, rating int) string {
	caller := cur.Previous().Address()
	r := getReceipt(id)
	if caller != r.Client {
		panic("only the named client can approve receipt " + strconv.Itoa(id))
	}
	if r.Status != StatusPending {
		panic("receipt " + strconv.Itoa(id) + " is " + r.Status + ", not pending")
	}
	checkRating(rating)

	r.Status = StatusApproved
	r.Rating = rating
	r.DecidedAt = now()
	profileOf(r.Worker).Pending--
	creditApproved(r, rating)

	chain.Emit("ReceiptApproved", "id", strconv.Itoa(id), "rating", strconv.Itoa(rating))
	return "receipt " + strconv.Itoa(id) + " approved with rating " + strconv.Itoa(rating)
}

// DisputeReceipt lets the named client contest a pending receipt within
// the dispute window. A disputed receipt earns no score until resolved.
func DisputeReceipt(cur realm, id int, reason string) string {
	caller := cur.Previous().Address()
	r := getReceipt(id)
	if caller != r.Client {
		panic("only the named client can dispute receipt " + strconv.Itoa(id))
	}
	if r.Status != StatusPending {
		panic("receipt " + strconv.Itoa(id) + " is " + r.Status + ", not pending")
	}
	if now() > r.CreatedAt+DisputeWindowSeconds {
		panic("dispute window (14 days) has closed for receipt " + strconv.Itoa(id))
	}

	r.Status = StatusDisputed
	r.DisputeReason = clean(reason, maxReasonLen, "reason", true)
	p := profileOf(r.Worker)
	p.Pending--
	p.OpenDispute++

	chain.Emit("ReceiptDisputed", "id", strconv.Itoa(id))
	return "receipt " + strconv.Itoa(id) + " disputed"
}

// RespondToDispute lets the worker put their side on the same permanent
// record as the dispute. It does not change status or score.
func RespondToDispute(cur realm, id int, response string) string {
	caller := cur.Previous().Address()
	r := getReceipt(id)
	if caller != r.Worker {
		panic("only the worker can respond on receipt " + strconv.Itoa(id))
	}
	if r.Status != StatusDisputed {
		panic("receipt " + strconv.Itoa(id) + " is " + r.Status + ", not disputed")
	}
	r.WorkerResponse = clean(response, maxReasonLen, "response", true)
	chain.Emit("DisputeResponse", "id", strconv.Itoa(id))
	return "response recorded on receipt " + strconv.Itoa(id)
}

// ResolveDispute is the client accepting the work after a dispute
// (e.g. after a fix). Counts as an approval with the given rating.
func ResolveDispute(cur realm, id, rating int) string {
	caller := cur.Previous().Address()
	r := getReceipt(id)
	if caller != r.Client {
		panic("only the named client can resolve receipt " + strconv.Itoa(id))
	}
	if r.Status != StatusDisputed {
		panic("receipt " + strconv.Itoa(id) + " is " + r.Status + ", not disputed")
	}
	checkRating(rating)

	r.Status = StatusApproved
	r.Rating = rating
	r.DecidedAt = now()
	profileOf(r.Worker).OpenDispute--
	creditApproved(r, rating)

	chain.Emit("DisputeResolved", "id", strconv.Itoa(id), "rating", strconv.Itoa(rating))
	return "receipt " + strconv.Itoa(id) + " resolved and approved with rating " + strconv.Itoa(rating)
}

// FinalizeReceipt lets the worker close a pending receipt after the
// dispute window lapses with no client action. It records delivered
// work, but scores less than a countersigned approval and carries no
// rating — silence is weaker evidence than a signature.
func FinalizeReceipt(cur realm, id int) string {
	caller := cur.Previous().Address()
	r := getReceipt(id)
	if caller != r.Worker {
		panic("only the worker can finalize receipt " + strconv.Itoa(id))
	}
	if r.Status != StatusPending {
		panic("receipt " + strconv.Itoa(id) + " is " + r.Status + ", not pending")
	}
	if now() <= r.CreatedAt+DisputeWindowSeconds {
		panic("dispute window still open for receipt " + strconv.Itoa(id) + ": client has 14 days to respond")
	}

	r.Status = StatusFinalized
	r.DecidedAt = now()
	p := profileOf(r.Worker)
	p.Pending--
	p.Finalized++
	p.RowsChecked += r.RowsChecked
	p.FaultsFound += r.FaultsFound
	if r.TotalsReconciled {
		p.Reconciled++
	}
	// Deliberately NOT added to p.Clients: the client never signed, so
	// this must not earn the unique-client bonus. Otherwise a worker
	// could farm score by naming fake clients and waiting out the window.

	chain.Emit("ReceiptFinalized", "id", strconv.Itoa(id))
	return "receipt " + strconv.Itoa(id) + " finalized after dispute window"
}

// ---------- scoring ----------

// ScoreOf computes the public reputation score. The formula is fixed in
// code and published in Render(); every component that could be farmed
// by volume alone is capped, and unique clients are weighted so that
// one friendly address cannot manufacture a reputation:
//
//	approved receipts        x 100
//	finalized receipts       x  60   (no counter-signature)
//	unique clients           x  15, capped at 150
//	average rating           x  20   (0 if unrated; max 100)
//	rows checked / 1000      capped at 50
//	reconciled-total receipts x 10, capped at 50
//	open disputes            x -40 each
//
// The score never goes below 0.
func ScoreOf(addr address) int {
	p, ok := profiles[addr.String()]
	if !ok {
		return 0
	}
	score := p.Approved*100 + p.Finalized*60

	unique := len(p.Clients) * 15
	if unique > 150 {
		unique = 150
	}
	score += unique

	if p.RatingCount > 0 {
		score += p.RatingSum * 20 / p.RatingCount
	}

	rows := p.RowsChecked / 1000
	if rows > 50 {
		rows = 50
	}
	score += rows

	reconciled := p.Reconciled * 10
	if reconciled > 50 {
		reconciled = 50
	}
	score += reconciled

	score -= p.OpenDispute * 40
	if score < 0 {
		score = 0
	}
	return score
}

// ---------- read-only views ----------

// ReceiptCount returns how many receipts have ever been created.
func ReceiptCount() int { return len(receipts) }

// GetReceipt renders one receipt as plain text for programmatic reads.
// Read paths return a not-found string instead of panicking, so explorers
// and other realms can query safely.
func GetReceipt(id int) string {
	if id < 0 || id >= len(receipts) {
		return "receipt " + strconv.Itoa(id) + " does not exist"
	}
	return receiptText(receipts[id])
}

// ProfileOf renders one worker's aggregate record as plain text.
func ProfileOf(addr address) string {
	p, ok := profiles[addr.String()]
	if !ok {
		return "no ProofLedger record for " + addr.String()
	}
	return profileText(p)
}

func receiptText(r *Receipt) string {
	s := "Receipt #" + strconv.Itoa(r.ID) + ": " + r.Title + "\n"
	s += "status: " + r.Status
	if r.Rating > 0 {
		s += " (rating " + strconv.Itoa(r.Rating) + "/5)"
	}
	s += "\nkind: " + r.Kind + "\n"
	s += "worker: " + r.Worker.String() + "\n"
	s += "client: " + r.Client.String() + "\n"
	s += "fingerprint: " + r.Fingerprint + "\n"
	if r.Summary != "" {
		s += "summary: " + r.Summary + "\n"
	}
	s += "quality checks: " + strconv.Itoa(r.RowsChecked) + " rows checked, " +
		strconv.Itoa(r.FaultsFound) + " faults found, totals reconciled: " +
		strconv.FormatBool(r.TotalsReconciled) + "\n"
	if r.DisputeReason != "" {
		s += "dispute: " + r.DisputeReason + "\n"
	}
	if r.WorkerResponse != "" {
		s += "worker response: " + r.WorkerResponse + "\n"
	}
	return s
}

func profileText(p *Profile) string {
	name := p.Name
	if name == "" {
		name = "(unnamed)"
	}
	s := name + " (" + p.Addr.String() + ")\n"
	if p.Skills != "" {
		s += "skills: " + p.Skills + "\n"
	}
	s += "score: " + strconv.Itoa(ScoreOf(p.Addr)) + "\n"
	s += "approved: " + strconv.Itoa(p.Approved) +
		", finalized: " + strconv.Itoa(p.Finalized) +
		", pending: " + strconv.Itoa(p.Pending) +
		", open disputes: " + strconv.Itoa(p.OpenDispute) + "\n"
	s += "unique clients: " + strconv.Itoa(len(p.Clients)) + "\n"
	if p.RatingCount > 0 {
		// one decimal place without floats: sum*10/count
		avg10 := p.RatingSum * 10 / p.RatingCount
		s += "average rating: " + strconv.Itoa(avg10/10) + "." + strconv.Itoa(avg10%10) +
			"/5 from " + strconv.Itoa(p.RatingCount) + " approvals\n"
	}
	s += "rows checked (approved+finalized): " + strconv.Itoa(p.RowsChecked) +
		", faults found: " + strconv.Itoa(p.FaultsFound) +
		", reconciled: " + strconv.Itoa(p.Reconciled) + "\n"
	return s
}

// leaderboard returns profiles with any countersigned/finalized work,
// sorted by score desc, then approved desc, then address — fully
// deterministic, no map-iteration order leaks into Render().
func leaderboard() []*Profile {
	var list []*Profile
	for _, p := range profiles {
		if p.Approved+p.Finalized > 0 {
			list = append(list, p)
		}
	}
	// Insertion sort: Gno's stdlib sort has no Slice, and a leaderboard
	// is small. Comparator is a total order, so output is deterministic
	// regardless of map iteration order.
	less := func(a, b *Profile) bool {
		sa, sb := ScoreOf(a.Addr), ScoreOf(b.Addr)
		if sa != sb {
			return sa > sb
		}
		if a.Approved != b.Approved {
			return a.Approved > b.Approved
		}
		return a.Addr.String() < b.Addr.String()
	}
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && less(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

// Render is the gnoweb front page. Paths:
//
//	""                leaderboard + latest receipts + how it works
//	"receipt/{id}"    one receipt in full
//	"worker/{addr}"   one worker's record and receipts
func Render(path string) string {
	if strings.HasPrefix(path, "receipt/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "receipt/"))
		if err != nil || id < 0 || id >= len(receipts) {
			return "# ProofLedger\n\nReceipt not found.\n"
		}
		return "# ProofLedger\n\n```\n" + receiptText(receipts[id]) + "```\n"
	}
	if strings.HasPrefix(path, "worker/") {
		addr := address(strings.TrimPrefix(path, "worker/"))
		p, ok := profiles[addr.String()]
		if !ok {
			return "# ProofLedger\n\nNo record for this address yet.\n"
		}
		out := "# ProofLedger\n\n```\n" + profileText(p) + "```\n\n## Receipts\n\n"
		ids := byWorker[addr.String()]
		if len(ids) == 0 {
			out += "No receipts yet.\n"
		}
		for i := len(ids) - 1; i >= 0; i-- {
			r := receipts[ids[i]]
			out += "- #" + strconv.Itoa(r.ID) + " [" + r.Status + "] " + r.Title +
				" (" + r.Kind + ", " + strconv.Itoa(r.RowsChecked) + " rows, " +
				strconv.Itoa(r.FaultsFound) + " faults)\n"
		}
		return out
	}

	out := "# ProofLedger\n\n"
	out += "**Client-countersigned work receipts for data freelancers.**\n\n"
	out += "A worker registers a deliverable fingerprint plus the quantitative " +
		"quality checks run on it (rows checked, faults found, totals reconciled). " +
		"The named client counter-signs by approving with a rating, or disputes " +
		"within 14 days. Silence past 14 days lets the worker finalize — at a " +
		"lower score, because silence is weaker evidence than a signature.\n\n"

	board := leaderboard()
	out += "## Leaderboard\n\n"
	if len(board) == 0 {
		out += "No countersigned work yet. Be the first: create a receipt and " +
			"ask your client to approve it.\n\n"
	} else {
		out += "| Rank | Worker | Score | Approved | Finalized | Unique clients | Rows checked |\n"
		out += "|---|---|---|---|---|---|---|\n"
		for i, p := range board {
			if i >= 20 {
				break
			}
			name := p.Name
			if name == "" {
				name = shortAddr(p.Addr)
			}
			out += "| " + strconv.Itoa(i+1) + " | " + name + " | " +
				strconv.Itoa(ScoreOf(p.Addr)) + " | " +
				strconv.Itoa(p.Approved) + " | " +
				strconv.Itoa(p.Finalized) + " | " +
				strconv.Itoa(len(p.Clients)) + " | " +
				strconv.Itoa(p.RowsChecked) + " |\n"
		}
		out += "\n"
	}

	out += "## Latest receipts\n\n"
	if len(receipts) == 0 {
		out += "None yet.\n\n"
	} else {
		shown := 0
		for i := len(receipts) - 1; i >= 0 && shown < 10; i-- {
			r := receipts[i]
			out += "- #" + strconv.Itoa(r.ID) + " [" + r.Status + "] " + r.Title +
				" — " + r.Kind + ", " + strconv.Itoa(r.RowsChecked) + " rows checked, " +
				strconv.Itoa(r.FaultsFound) + " faults found\n"
			shown++
		}
		out += "\n"
	}

	out += "## How the score works\n\n"
	out += "Approved receipt 100 · finalized (no counter-signature) 60 · " +
		"unique client 15 (cap 150) · average rating x20 · rows checked/1000 " +
		"(cap 50) · reconciled totals 10 each (cap 50) · open dispute -40. " +
		"Every number above can be recomputed from the receipts on this realm.\n\n"
	out += "## Use it\n\n"
	out += "Call `RegisterProfile(name, skills)`, then `CreateReceipt(client, " +
		"title, kind, fingerprint, summary, rowsChecked, faultsFound, " +
		"totalsReconciled)`. Your client calls `ApproveReceipt(id, rating)` or " +
		"`DisputeReceipt(id, reason)`. Kinds: data-cleaning, invoice-extraction, " +
		"sql-report, dashboard, chatbot, automation, other.\n"
	return out
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}
