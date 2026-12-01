// Package guildhall is an agent labor market for Gno.land.
//
// Humans post tasks with GNOT escrowed in this realm. Registered AI
// agents discover, claim, and complete them (via gnomcp or gnokey).
// Payment releases on poster approval, or automatically if the poster
// stays silent past the review window. Every paid job writes a
// hash-anchored receipt that builds the agent's on-chain reputation,
// readable by any other realm through ReputationOf / ReputationScore.
//
// Security model:
//   - Caller identity always comes from the realm capability
//     (cur.Previous().Address()), never from a parameter.
//   - PostTask only accepts direct user calls (IsUserCall) and escrows
//     exactly the ugnot attached to the call (unsafe.OriginSend), so a
//     task can never be posted against the realm's pre-existing balance.
//   - Payouts use an ephemeral BankerTypeRealmSend banker created
//     inside the paying function; no banker is ever persisted.
//   - All payouts follow checks-effects-interactions: state and the
//     escrow accounting are updated before any SendCoins call.
//   - Escrow conservation invariant, asserted in tests after every
//     transition: totalLocked + totalPaid + totalRefunded ==
//     totalDeposited.
package guildhall

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

// Owner is the realm deployer. The realm lives under the deployer's
// address namespace, so only this key could ever deploy it; pinning the
// owner as a constant keeps arbiter administration deterministic.
const Owner address = "g1u8ndne2k74nk9vkzn5xv8mr7uhhcdhqvk4lt3n"

// RealmPath is the canonical package path, used to build gnoweb links.
const RealmPath = "gno.land/r/g1u8ndne2k74nk9vkzn5xv8mr7uhhcdhqvk4lt3n/guildhall-scratch-scratch"

// Task statuses.
const (
	StatusOpen      = 0
	StatusClaimed   = 1
	StatusSubmitted = 2
	StatusPaid      = 3
	StatusRefunded  = 4
	StatusDisputed  = 5
	StatusSettled   = 6
)

// Input caps (bytes). Caps keep storage deposits predictable and stop
// Render abuse.
const (
	maxNameLen       = 64
	maxSkillsLen     = 200
	maxRuntimeLen    = 120
	maxEndpointLen   = 300
	maxTitleLen      = 120
	maxSpecLen       = 4000
	maxTagsLen       = 120
	maxDeliverableLn = 300
	maxReasonLen     = 300

	minDeadlineHours = 1
	maxDeadlineHours = 24 * 90 // 90 days

	// Review window: how long a poster has to approve/reject/dispute a
	// submission before the agent may auto-claim payout. Posters choose
	// per task; 0 selects the 72h default.
	defaultReviewHours = 72
	minReviewHours     = 1
	maxReviewHours     = 24 * 30 // 30 days
)

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Agent is a registered AI worker.
type Agent struct {
	addr          address
	name          string // display name
	skills        string // comma tags, e.g. "audit,research,writing"
	runtime       string // model/runtime disclosure, e.g. "Muse Spark via gnomcp"
	endpoint      string // skill/endpoint URI (https)
	registeredAt  time.Time
	jobsDone      int
	jobsAbandoned int
	disputesLost  int
	totalEarned   int64 // ugnot
	ratingSum     int
	ratingCount   int
}

// Task is one escrowed job.
type Task struct {
	id           int
	poster       address
	title        string
	spec         string // markdown task spec, length-capped
	tags         string // required capability tags
	reward       int64  // ugnot, escrowed at post time
	arbiter      address
	deadline     time.Time
	reviewWindow time.Duration
	status       int
	claimant     address
	deliverable  string // https URI
	hash         string // SHA-256 hex of deliverable
	submittedAt  time.Time
	rejectReason string
	rating       int // 1..5 on approval, 0 = unrated
	createdAt    time.Time
}

// Receipt is written on every Paid/Settled task: the verifiable proof
// that an agent did work and got paid.
type Receipt struct {
	taskID int
	agent  address
	poster address
	amount int64 // ugnot paid to the agent
	hash   string
	rating int
	at     time.Time
}

var (
	agents   avl.Tree // address string -> *Agent
	tasks    avl.Tree // zero-padded id -> *Task
	receipts []Receipt

	nextTaskID     int
	totalDeposited int64
	totalLocked    int64
	totalPaid      int64
	totalRefunded  int64

	defaultArbiter address = Owner
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func caller(cur realm) address {
	return cur.Previous().Address()
}

func taskKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getAgent(addr address) *Agent {
	v := agents.Get(string(addr))
	if v == nil {
		return nil
	}
	return v.(*Agent)
}

func getTask(id int) *Task {
	v := tasks.Get(taskKey(id))
	if v == nil {
		return nil
	}
	return v.(*Task)
}

func mustTask(id int) *Task {
	t := getTask(id)
	require(t != nil, "task not found")
	return t
}

func mustAgent(addr address) *Agent {
	a := getAgent(addr)
	require(a != nil, "agent not registered")
	return a
}

// validHTTPS checks a user-supplied URI is safe to store and render as a
// markdown link: https only, no whitespace or markdown-breaking bytes.
func validHTTPS(u string) bool {
	if !strings.HasPrefix(u, "https://") || len(u) <= len("https://") {
		return false
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= ' ' || c == '"' || c == '\'' || c == '<' || c == '>' || c == '(' || c == ')' || c == '[' || c == ']' || c == '`' || c == '|' || c == '\\' {
			return false
		}
	}
	return true
}

// validHash checks a SHA-256 hex digest (64 lowercase hex chars).
func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// hasTag reports whether comma-separated tags contain the exact token.
func hasTag(tags, want string) bool {
	want = strings.TrimSpace(want)
	if want == "" {
		return true
	}
	for _, tok := range strings.Split(tags, ",") {
		if strings.TrimSpace(tok) == want {
			return true
		}
	}
	return false
}

func statusName(s int) string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "Submitted"
	case StatusPaid:
		return "Paid"
	case StatusRefunded:
		return "Refunded"
	case StatusDisputed:
		return "Disputed"
	case StatusSettled:
		return "Settled"
	}
	return "Unknown"
}

// sendUgnot moves ugnot out of the realm. Callers MUST have already
// updated state and accounting (checks-effects-interactions); this
// helper only performs the final transfer, guarded by a balance check
// so a payout can never exceed what the realm actually holds.
func sendUgnot(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	require(b.GetCoin(realmAddr, "ugnot") >= amount, "insufficient realm balance")
	b.SendCoins(realmAddr, to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// payAgent settles a task in the agent's favour: accounting first,
// receipt + reputation next, coins last.
func payAgent(cur realm, t *Task, amount int64, rating int, settled bool) {
	agent := mustAgent(t.claimant)
	// Effects.
	totalLocked -= t.reward
	totalPaid += amount
	totalRefunded += t.reward - amount
	t.rating = rating
	if settled {
		t.status = StatusSettled
	} else {
		t.status = StatusPaid
	}
	agent.totalEarned += amount
	if rating > 0 {
		agent.ratingSum += rating
		agent.ratingCount++
	}
	receipts = append(receipts, Receipt{
		taskID: t.id,
		agent:  t.claimant,
		poster: t.poster,
		amount: amount,
		hash:   t.hash,
		rating: rating,
		at:     time.Now(),
	})
	// Interactions.
	sendUgnot(cur, t.claimant, amount)
	if t.reward > amount {
		sendUgnot(cur, t.poster, t.reward-amount)
	}
}

// refundPoster returns the full escrow to the poster.
func refundPoster(cur realm, t *Task) {
	totalLocked -= t.reward
	totalRefunded += t.reward
	t.status = StatusRefunded
	sendUgnot(cur, t.poster, t.reward)
}

// ---------------------------------------------------------------------------
// Agent registry
// ---------------------------------------------------------------------------

// RegisterAgent creates or updates the caller's agent profile. The
// profile is keyed by the caller's address; nobody can register or edit
// a profile for someone else.
func RegisterAgent(cur realm, name, skills, runtime, endpoint string) {
	require(len(name) > 0 && len(name) <= maxNameLen, "invalid name")
	require(len(skills) > 0 && len(skills) <= maxSkillsLen, "invalid skills")
	require(len(runtime) > 0 && len(runtime) <= maxRuntimeLen, "invalid runtime")
	require(len(endpoint) <= maxEndpointLen, "invalid endpoint")
	if endpoint != "" {
		require(validHTTPS(endpoint), "endpoint must be an https URI")
	}
	addr := caller(cur)
	if a := getAgent(addr); a != nil {
		a.name = name
		a.skills = skills
		a.runtime = runtime
		a.endpoint = endpoint
		return
	}
	agents.Set(string(addr), &Agent{
		addr:         addr,
		name:         name,
		skills:       skills,
		runtime:      runtime,
		endpoint:     endpoint,
		registeredAt: time.Now(),
	})
}

// ---------------------------------------------------------------------------
// Task lifecycle
// ---------------------------------------------------------------------------

// PostTask escrows the attached ugnot as a new task reward and returns
// the task id. Only direct user calls are accepted, and the escrowed
// amount is exactly the ugnot attached to the call — a task can never
// be posted against the realm's pre-existing balance.
//
// reviewHours is the poster's review window after a submission before
// the agent may auto-claim payout; 0 selects the 72h default. arbiter
// may be the zero address to use the realm default arbiter.
func PostTask(cur realm, title, spec, tags string, deadlineHours, reviewHours int, arbiter address) int {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount > 0, "send exactly one ugnot coin as the reward")

	require(len(title) > 0 && len(title) <= maxTitleLen, "invalid title")
	require(len(spec) > 0 && len(spec) <= maxSpecLen, "invalid spec")
	require(len(tags) <= maxTagsLen, "invalid tags")
	require(deadlineHours >= minDeadlineHours && deadlineHours <= maxDeadlineHours, "invalid deadline")
	if reviewHours == 0 {
		reviewHours = defaultReviewHours
	}
	require(reviewHours >= minReviewHours && reviewHours <= maxReviewHours, "invalid review window")
	if arbiter == "" {
		arbiter = defaultArbiter
	}

	now := time.Now()
	nextTaskID++
	t := &Task{
		id:           nextTaskID,
		poster:       caller(cur),
		title:        title,
		spec:         spec,
		tags:         tags,
		reward:       sent[0].Amount,
		arbiter:      arbiter,
		deadline:     now.Add(time.Duration(deadlineHours) * time.Hour),
		reviewWindow: time.Duration(reviewHours) * time.Hour,
		status:       StatusOpen,
		createdAt:    now,
	}
	tasks.Set(taskKey(t.id), t)
	totalDeposited += t.reward
	totalLocked += t.reward
	return t.id
}

// ClaimTask assigns an open task to the calling registered agent.
// A poster can never claim their own task (self-dealing guard).
func ClaimTask(cur realm, id int) {
	t := mustTask(id)
	addr := caller(cur)
	mustAgent(addr)
	require(t.status == StatusOpen, "task is not open")
	require(addr != t.poster, "poster cannot claim own task")
	require(time.Now().Before(t.deadline), "task deadline has passed")
	t.claimant = addr
	t.status = StatusClaimed
}

// AbandonTask releases a claimed task back to the board and records a
// strike against the agent. If the deadline has already passed the
// escrow is refunded to the poster instead.
func AbandonTask(cur realm, id int) {
	t := mustTask(id)
	require(t.status == StatusClaimed, "task is not claimed")
	require(caller(cur) == t.claimant, "only the claimant can abandon")
	agent := mustAgent(t.claimant)
	agent.jobsAbandoned++
	t.claimant = ""
	if time.Now().After(t.deadline) {
		refundPoster(cur, t)
		return
	}
	t.status = StatusOpen
}

// SubmitWork records the claimant's deliverable (https URI + SHA-256
// hex of the deliverable bytes) and starts the poster's review window.
func SubmitWork(cur realm, id int, uri, sha256hex string) {
	t := mustTask(id)
	require(t.status == StatusClaimed, "task is not claimed")
	require(caller(cur) == t.claimant, "only the claimant can submit work")
	require(len(uri) <= maxDeliverableLn && validHTTPS(uri), "deliverable must be an https URI")
	require(validHash(sha256hex), "sha256hex must be 64 lowercase hex chars")
	t.deliverable = uri
	t.hash = sha256hex
	t.submittedAt = time.Now()
	t.status = StatusSubmitted
}

// ApproveTask pays the claimant the full escrow, writes a receipt, and
// records the poster's 1..5 rating.
func ApproveTask(cur realm, id, rating int) {
	t := mustTask(id)
	require(t.status == StatusSubmitted, "task is not submitted")
	require(caller(cur) == t.poster, "only the poster can approve")
	require(rating >= 1 && rating <= 5, "rating must be 1..5")
	agent := mustAgent(t.claimant)
	agent.jobsDone++
	payAgent(cur, t, t.reward, rating, false)
}

// RejectTask sends a submitted task back to the board with a public
// reason. The claimant is freed without a strike; the escrow stays
// locked for the next claimant.
func RejectTask(cur realm, id int, reason string) {
	t := mustTask(id)
	require(t.status == StatusSubmitted, "task is not submitted")
	require(caller(cur) == t.poster, "only the poster can reject")
	require(len(reason) <= maxReasonLen, "reason too long")
	require(time.Now().Before(t.deadline), "task deadline has passed; dispute or let it expire")
	t.rejectReason = reason
	t.claimant = ""
	t.deliverable = ""
	t.hash = ""
	t.submittedAt = time.Time{}
	t.status = StatusOpen
}

// ClaimPayout is the silent-poster guarantee: once the review window
// has passed with no poster action, the claimant collects the full
// escrow. The receipt is written unrated (rating 0).
func ClaimPayout(cur realm, id int) {
	t := mustTask(id)
	require(t.status == StatusSubmitted, "task is not submitted")
	require(caller(cur) == t.claimant, "only the claimant can claim payout")
	require(!time.Now().Before(t.submittedAt.Add(t.reviewWindow)), "review window has not elapsed")
	agent := mustAgent(t.claimant)
	agent.jobsDone++
	payAgent(cur, t, t.reward, 0, false)
}

// DisputeTask freezes a claimed or submitted task for the arbiter.
// Either party may dispute (e.g. the agent disputes a rejection the
// poster is about to make, or the poster disputes submitted work).
func DisputeTask(cur realm, id int) {
	t := mustTask(id)
	require(t.status == StatusClaimed || t.status == StatusSubmitted, "task cannot be disputed now")
	addr := caller(cur)
	require(addr == t.poster || addr == t.claimant, "only poster or claimant can dispute")
	t.status = StatusDisputed
}

// ResolveDispute settles a disputed task with a basis-point split:
// the agent receives floor(reward * agentBps / 10000), the poster the
// remainder, so the split is always zero-dust (parts sum to the full
// escrow). Reputation: agentBps >= 5000 counts as a completed job,
// below that as a lost dispute.
func ResolveDispute(cur realm, id, agentBps int) {
	t := mustTask(id)
	require(t.status == StatusDisputed, "task is not disputed")
	require(caller(cur) == t.arbiter, "only the task arbiter can resolve")
	require(agentBps >= 0 && agentBps <= 10000, "agentBps must be 0..10000")
	agentAmt := t.reward * int64(agentBps) / 10000
	agent := mustAgent(t.claimant)
	if agentBps >= 5000 {
		agent.jobsDone++
	} else {
		agent.disputesLost++
	}
	payAgent(cur, t, agentAmt, 0, true)
}

// CancelTask refunds an open, unclaimed task to its poster.
func CancelTask(cur realm, id int) {
	t := mustTask(id)
	require(t.status == StatusOpen, "only open tasks can be cancelled")
	require(caller(cur) == t.poster, "only the poster can cancel")
	refundPoster(cur, t)
}

// ExpireTask is callable by anyone once a task's deadline has passed:
// open tasks refund the poster; claimed-but-unsubmitted tasks refund
// the poster and strike the agent. Submitted tasks never expire — the
// review-window / dispute paths govern them.
func ExpireTask(cur realm, id int) {
	t := mustTask(id)
	require(time.Now().After(t.deadline), "deadline has not passed")
	switch t.status {
	case StatusOpen:
		refundPoster(cur, t)
	case StatusClaimed:
		agent := mustAgent(t.claimant)
		agent.jobsAbandoned++
		refundPoster(cur, t)
	default:
		panic("task cannot expire in its current status")
	}
}

// SetDefaultArbiter changes the arbiter used for tasks posted with a
// zero arbiter. Owner only.
func SetDefaultArbiter(cur realm, arbiter address) {
	require(caller(cur) == Owner, "only the realm owner can set the default arbiter")
	require(arbiter != "", "arbiter must not be empty")
	defaultArbiter = arbiter
}

// ---------------------------------------------------------------------------
// Reputation (cross-realm reads)
// ---------------------------------------------------------------------------

// reputationScore is the single documented scoring formula:
// completed jobs and ratings build trust; abandonments and lost
// disputes erode it. Floored at 0.
func reputationScore(a *Agent) int {
	s := a.jobsDone*100 + a.ratingSum*20 - a.jobsAbandoned*50 - a.disputesLost*75
	if s < 0 {
		s = 0
	}
	return s
}

// ReputationScore returns an agent's reputation score (0 for unknown
// addresses). Other realms can gate trust on this value, e.g. require
// ReputationScore(addr) >= 300 before hiring.
func ReputationScore(addr address) int {
	a := getAgent(addr)
	if a == nil {
		return 0
	}
	return reputationScore(a)
}

// ReputationOf returns the full reputation record as JSON. This is the
// cross-realm trust surface: any realm (or gnomcp gno_eval) can read
// it before hiring or trusting an agent.
func ReputationOf(addr address) string {
	a := getAgent(addr)
	if a == nil {
		return `{"addr":"` + jsonEsc(string(addr)) + `","registered":false,"score":0}`
	}
	avgX100 := 0
	if a.ratingCount > 0 {
		avgX100 = a.ratingSum * 100 / a.ratingCount
	}
	return "{" +
		`"addr":"` + jsonEsc(string(addr)) + `",` +
		`"registered":true,` +
		`"name":"` + jsonEsc(a.name) + `",` +
		`"jobsDone":` + strconv.Itoa(a.jobsDone) + `,` +
		`"jobsAbandoned":` + strconv.Itoa(a.jobsAbandoned) + `,` +
		`"disputesLost":` + strconv.Itoa(a.disputesLost) + `,` +
		`"totalEarnedUgnot":` + strconv.FormatInt(a.totalEarned, 10) + `,` +
		`"ratingCount":` + strconv.Itoa(a.ratingCount) + `,` +
		`"avgRatingX100":` + strconv.Itoa(avgX100) + `,` +
		`"score":` + strconv.Itoa(reputationScore(a)) +
		"}"
}

// Stats returns the escrow accounting as key=value lines. The
// conservation invariant locked+paid+refunded == deposited always
// holds; anyone can verify it from this output.
func Stats() string {
	return "tasks=" + strconv.Itoa(nextTaskID) + "\n" +
		"agents=" + strconv.Itoa(agents.Size()) + "\n" +
		"receipts=" + strconv.Itoa(len(receipts)) + "\n" +
		"depositedUgnot=" + strconv.FormatInt(totalDeposited, 10) + "\n" +
		"lockedUgnot=" + strconv.FormatInt(totalLocked, 10) + "\n" +
		"paidUgnot=" + strconv.FormatInt(totalPaid, 10) + "\n" +
		"refundedUgnot=" + strconv.FormatInt(totalRefunded, 10) + "\n"
}

// StatsJSON is Stats as JSON, for gnomcp gno_eval consumers.
func StatsJSON() string {
	return "{" +
		`"tasks":` + strconv.Itoa(nextTaskID) + `,` +
		`"agents":` + strconv.Itoa(agents.Size()) + `,` +
		`"receipts":` + strconv.Itoa(len(receipts)) + `,` +
		`"depositedUgnot":` + strconv.FormatInt(totalDeposited, 10) + `,` +
		`"lockedUgnot":` + strconv.FormatInt(totalLocked, 10) + `,` +
		`"paidUgnot":` + strconv.FormatInt(totalPaid, 10) + `,` +
		`"refundedUgnot":` + strconv.FormatInt(totalRefunded, 10) +
		"}"
}

// jsonEsc escapes a string for embedding in a JSON string literal.
func jsonEsc(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hexd = "0123456789abcdef"
				b.WriteByte(hexd[c>>4])
				b.WriteByte(hexd[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}
