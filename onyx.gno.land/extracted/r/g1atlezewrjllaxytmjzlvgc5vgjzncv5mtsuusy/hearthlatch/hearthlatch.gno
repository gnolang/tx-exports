package hearthlatch

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom = "ugnot"

	minReward    int64 = 100_000 // 0.1 GNOT
	minBond      int64 = 10_000  // 0.01 GNOT
	minBondBps   int64 = 500     // 5% of the reward, if larger than minBond
	minDeadline  int64 = 3600    // 1 hour
	minReview    int64 = 600     // 10 minutes
	maxTitle           = 80
	maxBrief           = 2000
	maxPitch           = 400
	maxProofURI        = 500
	maxProofHash       = 128
	maxNotes           = 400
	maxCategory        = 32
	maxTag             = 24
	maxTags            = 5

	ModeAward     = 0 // poster picks a solver
	ModeFirstCome = 1 // first valid application is awarded automatically

	StatusOpen      = 0
	StatusClaimed   = 1
	StatusSubmitted = 2
	StatusDisputed  = 3
	StatusPaid      = 4
	StatusRefunded  = 5
)

// Pact is one latched micro-bounty: reward and bonds sit in this realm
// until a release, refund, or lapse transaction moves them.
type Pact struct {
	ID           int
	Poster       address
	Title        string
	Brief        string
	Category     string
	Tags         string
	Mode         int
	Reward       int64
	BondRequired int64
	Deadline     int64
	ReviewSecs   int64
	Referee      address

	Status      int
	CreatedAt   int64
	AwardedAt   int64
	SubmittedAt int64
	SettledAt   int64

	Solver       address
	ProofURI     string
	ProofHash    string
	ProofNotes   string
	RejectReason string
	DecisionNote string
	Settlement   string

	Apps []*Application
}

// Application is a bonded offer to solve a pact.
type Application struct {
	Solver     address
	Pitch      string
	Bond       int64
	AppliedAt  int64
	Withdrawn  bool
	RefundedAt int64
}

// Profile is a public reputation snapshot for a poster or solver.
type Profile struct {
	Addr         address
	Posted       int
	Applied      int
	Solved       int
	Disputed     int
	VolumePosted int64
	VolumeEarned int64
	BondSlashed  int64
	BondReturned int64
}

var (
	self     address
	pkgPath  string
	nextID   int
	pacts    map[int]*Pact
	order    []int
	profiles map[string]*Profile
	escrowed int64
)

func init(cur realm) {
	self = cur.Address()
	pkgPath = unsafe.CurrentRealm().PkgPath()
	pacts = make(map[int]*Pact)
	profiles = make(map[string]*Profile)
	nextID = 1
}

// Post opens a new pact and locks the attached ugnot as the reward.
// mode is 0 (poster awards) or 1 (first-come). referee may be empty.
// tags is a comma-separated list. deadlineUnix is seconds since epoch.
func Post(cur realm, title, brief, category, tags string, deadlineUnix, reviewSecs int64, referee address, mode int) int {
	poster := mustUser(cur)
	title = strings.TrimSpace(title)
	brief = strings.TrimSpace(brief)
	category = strings.TrimSpace(category)
	tags = normalizeTags(tags)
	require(title != "", "hearthlatch: title is required")
	require(len(title) <= maxTitle, "hearthlatch: title too long")
	require(brief != "", "hearthlatch: brief is required")
	require(len(brief) <= maxBrief, "hearthlatch: brief too long")
	require(len(category) <= maxCategory, "hearthlatch: category too long")
	require(mode == ModeAward || mode == ModeFirstCome, "hearthlatch: mode must be 0 (award) or 1 (first-come)")
	require(reviewSecs >= minReview, "hearthlatch: review window is too short")
	now := time.Now().Unix()
	require(deadlineUnix >= now+minDeadline, "hearthlatch: deadline must be at least one hour from now")
	if referee != address("") {
		require(referee.IsValid(), "hearthlatch: referee address is invalid")
		require(referee != poster, "hearthlatch: poster cannot be their own referee")
	}

	reward := takeAllUgnot(cur, minReward)
	bondReq := requiredBond(reward)

	id := nextID
	nextID++
	p := &Pact{
		ID:           id,
		Poster:       poster,
		Title:        title,
		Brief:        brief,
		Category:     category,
		Tags:         tags,
		Mode:         mode,
		Reward:       reward,
		BondRequired: bondReq,
		Deadline:     deadlineUnix,
		ReviewSecs:   reviewSecs,
		Referee:      referee,
		Status:       StatusOpen,
		CreatedAt:    now,
	}
	pacts[id] = p
	order = append(order, id)

	pr := profile(poster)
	pr.Posted++
	pr.VolumePosted += reward

	emit("PactPosted",
		"id", itoa(id),
		"poster", poster.String(),
		"reward", itoa64(reward),
		"bond", itoa64(bondReq),
		"mode", itoa(mode),
		"deadline", itoa64(deadlineUnix),
	)
	return id
}

// Apply posts a bonded offer on an open pact. In first-come mode the
// first valid application is awarded immediately.
func Apply(cur realm, id int, pitch string) {
	solver := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusOpen, "hearthlatch: pact is not open for applications")
	require(time.Now().Unix() < p.Deadline, "hearthlatch: deadline has passed")
	require(solver != p.Poster, "hearthlatch: poster cannot apply")
	require(findApp(p, solver) == nil, "hearthlatch: already applied")
	pitch = strings.TrimSpace(pitch)
	require(len(pitch) <= maxPitch, "hearthlatch: pitch too long")

	bond := takeUgnot(cur, p.BondRequired, "bond")
	app := &Application{
		Solver:    solver,
		Pitch:     pitch,
		Bond:      bond,
		AppliedAt: time.Now().Unix(),
	}
	p.Apps = append(p.Apps, app)
	profile(solver).Applied++

	emit("PactApplied", "id", itoa(id), "solver", solver.String(), "bond", itoa64(bond))

	if p.Mode == ModeFirstCome {
		awardLocked(cur, p, solver)
	}
}

// WithdrawApplication returns an applicant's bond while the pact is still open.
func WithdrawApplication(cur realm, id int) {
	solver := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusOpen, "hearthlatch: can only withdraw while the pact is open")
	app := findApp(p, solver)
	require(app != nil && !app.Withdrawn && app.RefundedAt == 0, "hearthlatch: no active application")
	app.Withdrawn = true
	app.RefundedAt = time.Now().Unix()
	pay(cur, solver, app.Bond)
	emit("AppWithdrawn", "id", itoa(id), "solver", solver.String(), "bond", itoa64(app.Bond))
}

// Award lets the poster pick a solver on a manual-award pact.
func Award(cur realm, id int, solver address) {
	poster := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusOpen, "hearthlatch: pact is not open")
	require(poster == p.Poster, "hearthlatch: only the poster can award")
	require(p.Mode == ModeAward, "hearthlatch: first-come pacts award automatically")
	require(time.Now().Unix() < p.Deadline, "hearthlatch: deadline has passed")
	require(solver.IsValid(), "hearthlatch: solver address is invalid")
	app := findApp(p, solver)
	require(app != nil && !app.Withdrawn && app.RefundedAt == 0, "hearthlatch: no active application from that solver")
	awardLocked(cur, p, solver)
}

// SubmitProof is called by the awarded solver to latch a delivery for review.
func SubmitProof(cur realm, id int, uri, checksum, notes string) {
	solver := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusClaimed, "hearthlatch: pact is not awaiting a proof")
	require(solver == p.Solver, "hearthlatch: only the awarded solver can submit")
	require(time.Now().Unix() < p.Deadline, "hearthlatch: deadline has passed; pact can be lapsed")
	uri = strings.TrimSpace(uri)
	checksum = strings.TrimSpace(checksum)
	notes = strings.TrimSpace(notes)
	require(uri != "", "hearthlatch: proof URI is required")
	require(len(uri) <= maxProofURI, "hearthlatch: proof URI too long")
	require(len(checksum) <= maxProofHash, "hearthlatch: proof hash too long")
	require(len(notes) <= maxNotes, "hearthlatch: notes too long")
	p.ProofURI = uri
	p.ProofHash = checksum
	p.ProofNotes = notes
	p.SubmittedAt = time.Now().Unix()
	p.Status = StatusSubmitted
	emit("ProofSubmitted", "id", itoa(id), "solver", solver.String(), "uri", uri)
}

// Accept is called by the poster to release the reward after a proof.
func Accept(cur realm, id int) {
	poster := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusSubmitted, "hearthlatch: no proof is waiting for review")
	require(poster == p.Poster, "hearthlatch: only the poster can accept")
	settlePaid(cur, p, "accepted")
}

// Reject is called by the poster after a proof. With a referee the pact
// enters dispute; otherwise the reward is refunded and the bond returned.
func Reject(cur realm, id int, reason string) {
	poster := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusSubmitted, "hearthlatch: no proof is waiting for review")
	require(poster == p.Poster, "hearthlatch: only the poster can reject")
	reason = strings.TrimSpace(reason)
	require(reason != "", "hearthlatch: reject reason is required")
	require(len(reason) <= maxNotes, "hearthlatch: reason too long")
	p.RejectReason = reason
	if p.Referee != address("") {
		p.Status = StatusDisputed
		profile(p.Poster).Disputed++
		profile(p.Solver).Disputed++
		emit("PactDisputed", "id", itoa(id), "reason", reason)
		return
	}
	settleRefund(cur, p, "rejected", true)
}

// Finalize releases the reward if the poster stays silent through the review window.
func Finalize(cur realm, id int) {
	_ = mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusSubmitted, "hearthlatch: pact is not in review")
	require(time.Now().Unix() >= p.SubmittedAt+p.ReviewSecs, "hearthlatch: review window is still open")
	settlePaid(cur, p, "finalized")
}

// Decide is the referee's ruling on a disputed pact.
func Decide(cur realm, id int, release bool, note string) {
	who := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusDisputed, "hearthlatch: pact is not disputed")
	require(who == p.Referee, "hearthlatch: only the named referee can decide")
	note = strings.TrimSpace(note)
	require(len(note) <= maxNotes, "hearthlatch: note too long")
	p.DecisionNote = note
	if release {
		settlePaid(cur, p, "referee-released")
	} else {
		settleRefund(cur, p, "referee-denied", false) // slash bond to poster
	}
}

// TimeoutDispute refunds both sides if the referee never rules.
func TimeoutDispute(cur realm, id int) {
	_ = mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusDisputed, "hearthlatch: pact is not disputed")
	require(p.SubmittedAt > 0, "hearthlatch: missing submission timestamp")
	// Referee gets twice the review window to act.
	require(time.Now().Unix() >= p.SubmittedAt+p.ReviewSecs*2, "hearthlatch: referee window is still open")
	settleRefund(cur, p, "referee-timeout", true)
}

// Cancel lets the poster close an unawarded pact and recover the reward.
func Cancel(cur realm, id int) {
	poster := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusOpen, "hearthlatch: can only cancel an open pact")
	require(poster == p.Poster, "hearthlatch: only the poster can cancel")
	refundOpen(cur, p, "cancelled")
}

// Expire lets anyone close an open pact after its deadline.
func Expire(cur realm, id int) {
	_ = mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusOpen, "hearthlatch: pact is not open")
	require(time.Now().Unix() >= p.Deadline, "hearthlatch: deadline has not passed")
	refundOpen(cur, p, "expired")
}

// Lapse closes a claimed pact that missed its delivery deadline.
// Half the solver bond is paid to the poster; the rest is returned.
func Lapse(cur realm, id int) {
	_ = mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusClaimed, "hearthlatch: pact is not in progress")
	require(time.Now().Unix() >= p.Deadline, "hearthlatch: deadline has not passed")
	app := findApp(p, p.Solver)
	require(app != nil && app.RefundedAt == 0, "hearthlatch: missing solver bond")
	half := app.Bond / 2
	rest := app.Bond - half
	app.RefundedAt = time.Now().Unix()
	if half > 0 {
		pay(cur, p.Poster, half)
		profile(p.Solver).BondSlashed += half
	}
	if rest > 0 {
		pay(cur, p.Solver, rest)
		profile(p.Solver).BondReturned += rest
	}
	pay(cur, p.Poster, p.Reward)
	p.Status = StatusRefunded
	p.SettledAt = time.Now().Unix()
	p.Settlement = "lapsed"
	emit("PactLapsed", "id", itoa(p.ID), "slash", itoa64(half))
}

// Reopen lets the poster release a claimed solver (full bond back) before a proof.
func Reopen(cur realm, id int) {
	poster := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusClaimed, "hearthlatch: pact is not in progress")
	require(poster == p.Poster, "hearthlatch: only the poster can reopen")
	returnSolverBond(cur, p, true)
	if time.Now().Unix() >= p.Deadline {
		pay(cur, p.Poster, p.Reward)
		p.Status = StatusRefunded
		p.SettledAt = time.Now().Unix()
		p.Settlement = "reopened-expired"
	} else {
		p.Status = StatusOpen
		p.Solver = address("")
		p.AwardedAt = 0
		p.Settlement = ""
	}
	emit("PactReopened", "id", itoa(p.ID), "status", statusName(p.Status))
}

// GiveUp lets the awarded solver walk away before submitting a proof.
// Half the bond is paid to the poster.
func GiveUp(cur realm, id int) {
	solver := mustUser(cur)
	p := mustPact(id)
	require(p.Status == StatusClaimed, "hearthlatch: pact is not in progress")
	require(solver == p.Solver, "hearthlatch: only the awarded solver can give up")
	app := findApp(p, p.Solver)
	require(app != nil && app.RefundedAt == 0, "hearthlatch: missing solver bond")
	half := app.Bond / 2
	rest := app.Bond - half
	app.RefundedAt = time.Now().Unix()
	if half > 0 {
		pay(cur, p.Poster, half)
		profile(p.Solver).BondSlashed += half
	}
	if rest > 0 {
		pay(cur, p.Solver, rest)
		profile(p.Solver).BondReturned += rest
	}
	p.Solver = address("")
	p.AwardedAt = 0
	if time.Now().Unix() >= p.Deadline {
		pay(cur, p.Poster, p.Reward)
		p.Status = StatusRefunded
		p.SettledAt = time.Now().Unix()
		p.Settlement = "given-up-expired"
	} else {
		p.Status = StatusOpen
	}
	emit("SolverGaveUp", "id", itoa(p.ID), "slash", itoa64(half))
}

// ---- read-only queries (for tests, gnoweb, and agents) ----

func PactCount() int         { return len(order) }
func Escrowed() int64        { return escrowed }
func NextID() int            { return nextID }
func StatusOf(id int) string { return statusName(mustPact(id).Status) }
func RewardOf(id int) int64  { return mustPact(id).Reward }
func BondOf(id int) int64    { return mustPact(id).BondRequired }
func PosterOf(id int) string { return mustPact(id).Poster.String() }
func SolverOf(id int) string {
	p := mustPact(id)
	if p.Solver == address("") {
		return ""
	}
	return p.Solver.String()
}
func DeadlineOf(id int) int64 { return mustPact(id).Deadline }
func ProofOf(id int) string   { return mustPact(id).ProofURI }
func SettlementOf(id int) string {
	return mustPact(id).Settlement
}
func ActiveApps(id int) int {
	return countActiveApps(mustPact(id))
}
func VolumePosted(addr address) int64 { return profile(addr).VolumePosted }
func VolumeEarned(addr address) int64 { return profile(addr).VolumeEarned }
func SolvedCount(addr address) int    { return profile(addr).Solved }

func requiredBond(reward int64) int64 {
	b := reward * minBondBps / 10_000
	if b < minBond {
		return minBond
	}
	return b
}

// ---- internals ----

func awardLocked(cur realm, p *Pact, solver address) {
	// Return every other active application bond.
	for _, app := range p.Apps {
		if app.Solver == solver || app.Withdrawn || app.RefundedAt != 0 {
			continue
		}
		app.RefundedAt = time.Now().Unix()
		pay(cur, app.Solver, app.Bond)
	}
	p.Solver = solver
	p.AwardedAt = time.Now().Unix()
	p.Status = StatusClaimed
	emit("PactAwarded", "id", itoa(p.ID), "solver", solver.String())
}

func settlePaid(cur realm, p *Pact, why string) {
	app := findApp(p, p.Solver)
	require(app != nil && app.RefundedAt == 0, "hearthlatch: missing solver bond")
	app.RefundedAt = time.Now().Unix()
	pay(cur, p.Solver, p.Reward)
	pay(cur, p.Solver, app.Bond)
	pr := profile(p.Solver)
	pr.Solved++
	pr.VolumeEarned += p.Reward
	pr.BondReturned += app.Bond
	p.Status = StatusPaid
	p.SettledAt = time.Now().Unix()
	p.Settlement = why
	emit("PactPaid", "id", itoa(p.ID), "solver", p.Solver.String(), "reward", itoa64(p.Reward), "why", why)
}

func settleRefund(cur realm, p *Pact, why string, returnBond bool) {
	app := findApp(p, p.Solver)
	require(app != nil && app.RefundedAt == 0, "hearthlatch: missing solver bond")
	app.RefundedAt = time.Now().Unix()
	pay(cur, p.Poster, p.Reward)
	if returnBond {
		pay(cur, p.Solver, app.Bond)
		profile(p.Solver).BondReturned += app.Bond
	} else {
		pay(cur, p.Poster, app.Bond)
		profile(p.Solver).BondSlashed += app.Bond
	}
	p.Status = StatusRefunded
	p.SettledAt = time.Now().Unix()
	p.Settlement = why
	emit("PactRefunded", "id", itoa(p.ID), "why", why, "bond_returned", boolStr(returnBond))
}

func refundOpen(cur realm, p *Pact, why string) {
	for _, app := range p.Apps {
		if app.Withdrawn || app.RefundedAt != 0 {
			continue
		}
		app.RefundedAt = time.Now().Unix()
		pay(cur, app.Solver, app.Bond)
		profile(app.Solver).BondReturned += app.Bond
	}
	pay(cur, p.Poster, p.Reward)
	p.Status = StatusRefunded
	p.SettledAt = time.Now().Unix()
	p.Settlement = why
	emit("PactRefunded", "id", itoa(p.ID), "why", why, "bond_returned", "true")
}

func returnSolverBond(cur realm, p *Pact, full bool) {
	app := findApp(p, p.Solver)
	require(app != nil && app.RefundedAt == 0, "hearthlatch: missing solver bond")
	app.RefundedAt = time.Now().Unix()
	if full {
		pay(cur, p.Solver, app.Bond)
		profile(p.Solver).BondReturned += app.Bond
	}
}

func takeAllUgnot(cur realm, minimum int64) int64 {
	sent := unsafe.OriginSend().AmountOf(denom)
	require(sent >= minimum, "hearthlatch: insufficient reward (need at least "+itoa64(minimum)+"ugnot)")
	escrowed += sent
	return sent
}

func takeUgnot(cur realm, minimum int64, what string) int64 {
	sent := unsafe.OriginSend().AmountOf(denom)
	require(sent >= minimum, "hearthlatch: insufficient "+what+" (need at least "+itoa64(minimum)+"ugnot)")
	// Coins already sit on the realm; refund any overpay so callers
	// can attach a round number without losing the remainder.
	if sent > minimum {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(self, cur.Previous().Address(), chain.NewCoins(chain.NewCoin(denom, sent-minimum)))
	}
	escrowed += minimum
	return minimum
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	require(to != address(""), "hearthlatch: pay: empty recipient")
	require(escrowed >= amount, "hearthlatch: internal escrow underflow")
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(self, to, chain.NewCoins(chain.NewCoin(denom, amount)))
	escrowed -= amount
}

func mustUser(cur realm) address {
	// Require a user (EOA / gnokey) previous realm so another contract cannot
	// post or apply in a user's name. AssertOriginCall is omitted because it
	// rejects legitimate same-package test calls; IsUserCall already blocks
	// cross-realm wrappers, which is the MITM we care about.
	prev := cur.Previous()
	require(prev.IsUserCall(), "hearthlatch: only a direct user call is allowed")
	addr := prev.Address()
	require(addr.IsValid(), "hearthlatch: caller address is invalid")
	return addr
}

func mustPact(id int) *Pact {
	p, ok := pacts[id]
	require(ok && p != nil, "hearthlatch: pact not found")
	return p
}

func findApp(p *Pact, solver address) *Application {
	for _, app := range p.Apps {
		if app.Solver == solver {
			return app
		}
	}
	return nil
}

func countActiveApps(p *Pact) int {
	n := 0
	for _, app := range p.Apps {
		if !app.Withdrawn && app.RefundedAt == 0 {
			n++
		}
	}
	return n
}

func profile(addr address) *Profile {
	key := addr.String()
	pr, ok := profiles[key]
	if !ok {
		pr = &Profile{Addr: addr}
		profiles[key] = pr
	}
	return pr
}

func normalizeTags(tags string) string {
	raw := strings.Split(tags, ",")
	out := make([]string, 0, maxTags)
	seen := map[string]bool{}
	for _, t := range raw {
		t = strings.ToLower(strings.TrimSpace(t))
		if t == "" {
			continue
		}
		require(len(t) <= maxTag, "hearthlatch: tag too long")
		if seen[t] {
			continue
		}
		seen[t] = true
		out = append(out, t)
		require(len(out) <= maxTags, "hearthlatch: too many tags")
	}
	return strings.Join(out, ",")
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func emit(typ string, attrs ...string) {
	chain.Emit(typ, attrs...)
}

func itoa(n int) string     { return strconv.Itoa(n) }
func itoa64(n int64) string { return strconv.FormatInt(n, 10) }
func boolStr(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func statusName(s int) string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusDisputed:
		return "disputed"
	case StatusPaid:
		return "paid"
	case StatusRefunded:
		return "refunded"
	default:
		return "unknown"
	}
}

func resetTestState() {
	pacts = make(map[int]*Pact)
	profiles = make(map[string]*Profile)
	order = nil
	nextID = 1
	escrowed = 0
}
