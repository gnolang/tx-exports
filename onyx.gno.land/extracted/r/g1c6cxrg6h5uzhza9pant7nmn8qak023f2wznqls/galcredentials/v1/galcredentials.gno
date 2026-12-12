package galcredentials

// GALcredentials v1 — Agent Passport / spending guard for AI agents on
// Gno.land.
//
// v1 keeps the v0 core (mint, per-transaction + daily limits, approval
// gate, suspend/reactivate/revoke kill switch, human-proof hash) and
// adds what an owner actually needs to trust an autonomous agent:
//
//   - Public audit log: every spend decision (allowed, denied,
//     needs-approval, approved, rejected) is recorded on-chain with
//     agent, recipient, category, amount, block height and time.
//     Anyone can read it; nothing an agent tries is invisible.
//   - Recipient allowlist: the owner can switch a credential to
//     allowlist-only, after which the agent may only spend to
//     recipients the owner explicitly approved.
//   - Per-category daily caps: e.g. "api" 500/day, "compute" 2000/day,
//     enforced on top of the overall daily limit.
//   - Credential expiry + renewal: passports expire; the owner renews.
//   - Public stats + a readable Render dashboard (totals, pending
//     approvals, recent audit entries, per-agent detail).
//
// Amounts are plain int64 units chosen by the owner (e.g. ugnot or
// cents); the realm authorizes and accounts, it does not custody funds.

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

type Status string

const (
	StatusActive    Status = "active"
	StatusSuspended Status = "suspended"
	StatusRevoked   Status = "revoked"
)

type SpendDecision string

const (
	SpendAllowed       SpendDecision = "allowed"
	SpendDenied        SpendDecision = "denied"
	SpendNeedsApproval SpendDecision = "needs_approval"
)

type ApprovalStatus string

const (
	ApprovalPending  ApprovalStatus = "pending"
	ApprovalApproved ApprovalStatus = "approved"
	ApprovalRejected ApprovalStatus = "rejected"
)

const (
	secondsPerDay        = 86400
	approvalWindowBlocks = 1000
	defaultCategory      = "general"
)

// Credential is one agent's passport.
type Credential struct {
	Agent           address
	Owner           address
	PerTxLimit      int64
	DailyLimit      int64
	SpentToday      int64
	LastSpendDay    int64
	Status          Status
	Runtime         string
	CreatedAt       int64
	ExpiresAt       int64 // unix seconds; 0 = never expires
	AllowlistOnly   bool
	TotalAuthorized int64 // lifetime allowed+approved amount
	HumanProofHash  string
	HumanProofSig   string
}

// Approval is one over-limit spend awaiting the owner.
type Approval struct {
	ID            int64
	Agent         address
	Recipient     address
	Category      string
	Amount        int64
	Status        ApprovalStatus
	CreatedHeight int64
	ExpiresHeight int64
}

// AuditEntry is one recorded spend decision. The log is append-only
// and public: owners, auditors and other realms can verify exactly
// what an agent attempted and what the guard decided.
type AuditEntry struct {
	ID        int64
	Agent     address
	Recipient address
	Category  string
	Amount    int64
	Decision  string // allowed | denied | needs_approval | approved | rejected
	Reason    string
	Height    int64
	Time      int64
}

var credentials = map[address]*Credential{}
var approvals = map[int64]*Approval{}
var nextApprovalID int64 = 1

var auditLog []AuditEntry
var nextAuditID int64 = 1

// allowlist[agent][recipient] = true when the owner approved it.
var allowlist = map[address]map[address]bool{}

// categoryCaps[agent][category] = daily cap (0/absent = no cap).
var categoryCaps = map[address]map[string]int64{}

// categorySpent[key] where key = agent|category|day.
var categorySpent = map[string]int64{}

var totalAuthorizedAll int64

func currentDay() int64 { return time.Now().Unix() / secondsPerDay }

func rolloverDay(cred *Credential) {
	today := currentDay()
	if cred.LastSpendDay != today {
		cred.SpentToday = 0
		cred.LastSpendDay = today
	}
}

func isExpired(cred *Credential) bool {
	return cred.ExpiresAt != 0 && time.Now().Unix() >= cred.ExpiresAt
}

func usable(cred *Credential) bool {
	return cred.Status == StatusActive && !isExpired(cred)
}

func logAudit(agent, recipient address, category string, amount int64, decision, reason string) {
	if category == "" {
		category = defaultCategory
	}
	auditLog = append(auditLog, AuditEntry{
		ID: nextAuditID, Agent: agent, Recipient: recipient,
		Category: category, Amount: amount, Decision: decision,
		Reason: reason, Height: runtime.ChainHeight(), Time: time.Now().Unix(),
	})
	nextAuditID++
}

func catKey(agent address, category string) string {
	return string(agent) + "|" + category + "|" + strconv.FormatInt(currentDay(), 10)
}

func categoryCapLeft(agent address, category string, amount int64) bool {
	caps, ok := categoryCaps[agent]
	if !ok {
		return true
	}
	capAmt, ok := caps[category]
	if !ok || capAmt <= 0 {
		return true
	}
	return categorySpent[catKey(agent, category)]+amount <= capAmt
}

func countSpend(cred *Credential, category string, amount int64) {
	if category == "" {
		category = defaultCategory
	}
	cred.SpentToday += amount
	cred.TotalAuthorized += amount
	totalAuthorizedAll += amount
	categorySpent[catKey(cred.Agent, category)] += amount
}

func mustOwner(cur realm, agent address) *Credential {
	cred, ok := credentials[agent]
	if !ok {
		panic("credential not found")
	}
	if cred.Owner != cur.Previous().Address() {
		panic("not credential owner")
	}
	return cred
}

// ---- Mint / limits / expiry ----

// Mint creates a credential that never expires. Caller is the owner.
func Mint(cur realm, agent address, perTxLimit, dailyLimit int64, runtimeName string) {
	mint(cur, agent, perTxLimit, dailyLimit, runtimeName, 0)
}

// MintWithExpiry creates a credential valid for validDays days.
func MintWithExpiry(cur realm, agent address, perTxLimit, dailyLimit int64, runtimeName string, validDays int64) {
	if validDays <= 0 {
		panic("validDays must be positive")
	}
	mint(cur, agent, perTxLimit, dailyLimit, runtimeName, time.Now().Unix()+validDays*secondsPerDay)
}

func mint(cur realm, agent address, perTxLimit, dailyLimit int64, runtimeName string, expiresAt int64) {
	if !cur.IsCurrent() {
		panic("not a live realm call")
	}
	if _, exists := credentials[agent]; exists {
		panic("credential already exists")
	}
	if perTxLimit < 0 || dailyLimit < 0 {
		panic("limits must not be negative")
	}
	credentials[agent] = &Credential{
		Agent: agent, Owner: cur.Previous().Address(),
		PerTxLimit: perTxLimit, DailyLimit: dailyLimit,
		LastSpendDay: currentDay(), Status: StatusActive,
		Runtime: runtimeName, CreatedAt: time.Now().Unix(),
		ExpiresAt: expiresAt,
	}
}

// Renew extends a credential's expiry by extraDays from now (or from
// the current expiry if it is still in the future). Owner only.
func Renew(cur realm, agent address, extraDays int64) {
	if extraDays <= 0 {
		panic("extraDays must be positive")
	}
	cred := mustOwner(cur, agent)
	base := time.Now().Unix()
	if cred.ExpiresAt > base {
		base = cred.ExpiresAt
	}
	cred.ExpiresAt = base + extraDays*secondsPerDay
}

func SetLimits(cur realm, agent address, perTxLimit, dailyLimit int64) {
	cred := mustOwner(cur, agent)
	if perTxLimit < 0 || dailyLimit < 0 {
		panic("limits must not be negative")
	}
	cred.PerTxLimit = perTxLimit
	cred.DailyLimit = dailyLimit
}

func Get(agent address) (Credential, bool) {
	cred, ok := credentials[agent]
	if !ok {
		return Credential{}, false
	}
	return *cred, true
}

// IsActive: credential exists, active, and not expired.
func IsActive(agent address) bool {
	cred, ok := credentials[agent]
	return ok && usable(cred)
}

// ---- Allowlist + category caps (owner controls) ----

// SetAllowlistOnly switches allowlist enforcement on/off. Owner only.
func SetAllowlistOnly(cur realm, agent address, only bool) {
	mustOwner(cur, agent).AllowlistOnly = only
}

// SetRecipientAllowed approves or removes one recipient. Owner only.
func SetRecipientAllowed(cur realm, agent, recipient address, allowed bool) {
	mustOwner(cur, agent)
	m, ok := allowlist[agent]
	if !ok {
		m = map[address]bool{}
		allowlist[agent] = m
	}
	if allowed {
		m[recipient] = true
	} else {
		delete(m, recipient)
	}
}

// IsRecipientAllowed reports whether a recipient is on the allowlist.
func IsRecipientAllowed(agent, recipient address) bool {
	m, ok := allowlist[agent]
	return ok && m[recipient]
}

// SetCategoryLimit sets a per-category daily cap (0 removes it).
func SetCategoryLimit(cur realm, agent address, category string, dailyCap int64) {
	mustOwner(cur, agent)
	if category == "" {
		panic("category must not be empty")
	}
	if dailyCap < 0 {
		panic("dailyCap must not be negative")
	}
	m, ok := categoryCaps[agent]
	if !ok {
		m = map[string]int64{}
		categoryCaps[agent] = m
	}
	if dailyCap == 0 {
		delete(m, category)
	} else {
		m[category] = dailyCap
	}
}

// CategorySpentToday returns today's authorized total for a category.
func CategorySpentToday(agent address, category string) int64 {
	if category == "" {
		category = defaultCategory
	}
	return categorySpent[catKey(agent, category)]
}

// ---- Spend authorization ----

// AuthorizeSpend is the v0-compatible seam (no recipient/category).
func AuthorizeSpend(cur realm, agent address, amount int64) SpendDecision {
	return authorize(agent, "", defaultCategory, amount, false)
}

// AuthorizeSpendTo is the v1 seam: recipient allowlist and category
// caps are enforced, and the decision is written to the audit log.
func AuthorizeSpendTo(cur realm, agent, recipient address, category string, amount int64) SpendDecision {
	if category == "" {
		category = defaultCategory
	}
	return authorize(agent, recipient, category, amount, true)
}

func authorize(agent, recipient address, category string, amount int64, checkRecipient bool) SpendDecision {
	cred, ok := credentials[agent]
	if !ok {
		logAudit(agent, recipient, category, amount, "denied", "unknown agent")
		return SpendDenied
	}
	if cred.Status != StatusActive {
		logAudit(agent, recipient, category, amount, "denied", "credential "+string(cred.Status))
		return SpendDenied
	}
	if isExpired(cred) {
		logAudit(agent, recipient, category, amount, "denied", "credential expired")
		return SpendDenied
	}
	if amount <= 0 {
		logAudit(agent, recipient, category, amount, "denied", "non-positive amount")
		return SpendDenied
	}
	if checkRecipient && cred.AllowlistOnly && !IsRecipientAllowed(agent, recipient) {
		logAudit(agent, recipient, category, amount, "denied", "recipient not on allowlist")
		return SpendDenied
	}
	rolloverDay(cred)
	if !categoryCapLeft(agent, category, amount) {
		logAudit(agent, recipient, category, amount, "denied", "category daily cap exceeded")
		return SpendDenied
	}
	if cred.SpentToday+amount > cred.DailyLimit {
		logAudit(agent, recipient, category, amount, "denied", "daily limit exceeded")
		return SpendDenied
	}
	if amount > cred.PerTxLimit {
		logAudit(agent, recipient, category, amount, "needs_approval", "over per-transaction limit")
		return SpendNeedsApproval
	}
	countSpend(cred, category, amount)
	logAudit(agent, recipient, category, amount, "allowed", "within limits")
	return SpendAllowed
}

// ---- Approval gate ----

// RequestApproval creates a pending approval for an over-limit spend.
func RequestApproval(cur realm, agent address, amount int64) int64 {
	return requestApproval(agent, "", defaultCategory, amount, false)
}

// RequestApprovalTo is the v1 form with recipient + category.
func RequestApprovalTo(cur realm, agent, recipient address, category string, amount int64) int64 {
	if category == "" {
		category = defaultCategory
	}
	return requestApproval(agent, recipient, category, amount, true)
}

func requestApproval(agent, recipient address, category string, amount int64, checkRecipient bool) int64 {
	cred, ok := credentials[agent]
	if !ok {
		panic("credential not found")
	}
	if !usable(cred) {
		panic("credential not active")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if checkRecipient && cred.AllowlistOnly && !IsRecipientAllowed(agent, recipient) {
		panic("recipient not on allowlist")
	}
	rolloverDay(cred)
	if amount <= cred.PerTxLimit {
		panic("spend does not need approval")
	}
	if cred.SpentToday+amount > cred.DailyLimit {
		panic("spend exceeds daily limit")
	}
	if !categoryCapLeft(agent, category, amount) {
		panic("category daily cap exceeded")
	}
	id := nextApprovalID
	nextApprovalID++
	h := runtime.ChainHeight()
	approvals[id] = &Approval{
		ID: id, Agent: agent, Recipient: recipient, Category: category,
		Amount: amount, Status: ApprovalPending,
		CreatedHeight: h, ExpiresHeight: h + approvalWindowBlocks,
	}
	return id
}

func GetApproval(id int64) (Approval, bool) {
	ap, ok := approvals[id]
	if !ok {
		return Approval{}, false
	}
	return *ap, true
}

// Approve authorizes a pending spend exactly once. Owner only; all
// limits are re-checked at approve time.
func Approve(cur realm, approvalID int64) {
	ap, ok := approvals[approvalID]
	if !ok {
		panic("approval not found")
	}
	cred := mustOwner(cur, ap.Agent)
	if ap.Status != ApprovalPending {
		panic("approval not pending")
	}
	if runtime.ChainHeight() > ap.ExpiresHeight {
		panic("approval expired")
	}
	if !usable(cred) {
		panic("credential not active")
	}
	rolloverDay(cred)
	if cred.SpentToday+ap.Amount > cred.DailyLimit {
		panic("spend exceeds daily limit")
	}
	if !categoryCapLeft(ap.Agent, ap.Category, ap.Amount) {
		panic("category daily cap exceeded")
	}
	countSpend(cred, ap.Category, ap.Amount)
	ap.Status = ApprovalApproved
	logAudit(ap.Agent, ap.Recipient, ap.Category, ap.Amount, "approved", "owner approved #"+strconv.FormatInt(ap.ID, 10))
}

// Reject closes a pending approval without counting anything.
func Reject(cur realm, approvalID int64) {
	ap, ok := approvals[approvalID]
	if !ok {
		panic("approval not found")
	}
	mustOwner(cur, ap.Agent)
	if ap.Status != ApprovalPending {
		panic("approval not pending")
	}
	ap.Status = ApprovalRejected
	logAudit(ap.Agent, ap.Recipient, ap.Category, ap.Amount, "rejected", "owner rejected #"+strconv.FormatInt(ap.ID, 10))
}

// ---- Lifecycle (kill switch) + human proof ----

func Suspend(cur realm, agent address) {
	cred := mustOwner(cur, agent)
	if cred.Status != StatusActive {
		panic("credential not active")
	}
	cred.Status = StatusSuspended
}

func Reactivate(cur realm, agent address) {
	cred := mustOwner(cur, agent)
	if cred.Status != StatusSuspended {
		panic("credential not suspended")
	}
	cred.Status = StatusActive
}

func Revoke(cur realm, agent address) {
	cred := mustOwner(cur, agent)
	if cred.Status == StatusRevoked {
		panic("credential already revoked")
	}
	cred.Status = StatusRevoked
}

// AttachHumanProof stores an off-chain-verified human-proof hash +
// signature. The realm records it; it cannot verify outside accounts.
func AttachHumanProof(cur realm, agent address, proofHash, proofSig string) {
	cred := mustOwner(cur, agent)
	if proofHash == "" {
		panic("human proof hash must not be empty")
	}
	cred.HumanProofHash = proofHash
	cred.HumanProofSig = proofSig
}

// ---- Audit log + stats (public reads) ----

func AuditCount() int64 { return int64(len(auditLog)) }

// GetAudit returns one audit entry by ID (1-based), or false.
func GetAudit(id int64) (AuditEntry, bool) {
	if id < 1 || id > int64(len(auditLog)) {
		return AuditEntry{}, false
	}
	return auditLog[id-1], true
}

// Stats returns public totals: credentials, active (incl. unexpired),
// lifetime authorized amount, pending approvals, audit entries.
func Stats() (int64, int64, int64, int64, int64) {
	var active, pending int64
	for _, cred := range credentials {
		if usable(cred) {
			active++
		}
	}
	for _, ap := range approvals {
		if ap.Status == ApprovalPending {
			pending++
		}
	}
	return int64(len(credentials)), active, totalAuthorizedAll, pending, int64(len(auditLog))
}

// ---- Render dashboard ----

const homeHeader = "# GALcredentials v1\n\n" +
	"**Agent Passport / spending guard for AI agents on Gno.land.**\n\n" +
	"Every agent gets an on-chain passport: per-transaction and daily " +
	"limits, a recipient allowlist, per-category daily caps, an " +
	"approval gate for over-limit spends, expiry + renewal, a kill " +
	"switch, and a **public audit log** of every spend decision.\n\n"

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func auditLine(e AuditEntry) string {
	to := string(e.Recipient)
	if to == "" {
		to = "-"
	}
	return "- #" + i64(e.ID) + " `" + e.Decision + "` agent " + string(e.Agent) +
		" to " + to + " [" + e.Category + "] amount " + i64(e.Amount) +
		" (" + e.Reason + ", height " + i64(e.Height) + ")\n"
}

// Render: "" = dashboard (stats, credentials, recent audit);
// "/<agent>" = one credential with controls + its audit trail;
// "/audit" = latest 50 audit entries.
func Render(path string) string {
	p := strings.Trim(path, "/:")
	if p == "audit" {
		out := homeHeader + "## Audit log (latest first)\n\n"
		if len(auditLog) == 0 {
			return out + "No spend decisions recorded yet.\n"
		}
		shown := 0
		for i := len(auditLog) - 1; i >= 0 && shown < 50; i-- {
			out += auditLine(auditLog[i])
			shown++
		}
		return out
	}
	if p == "" {
		total, active, authorized, pending, entries := Stats()
		out := homeHeader + "## Live stats\n\n" +
			"- Credentials: " + i64(total) + " (" + i64(active) + " active)\n" +
			"- Lifetime authorized spend: " + i64(authorized) + "\n" +
			"- Pending approvals: " + i64(pending) + "\n" +
			"- Audit entries: " + i64(entries) + " (see `:audit`)\n\n"
		if total == 0 {
			return out + "No credentials yet.\n"
		}
		out += "## Credentials\n\n"
		for _, cred := range credentials {
			out += "- " + string(cred.Agent) + ": " + string(cred.Status) +
				", per-tx " + i64(cred.PerTxLimit) +
				", daily " + i64(cred.DailyLimit) +
				", spent today " + i64(cred.SpentToday) +
				", lifetime " + i64(cred.TotalAuthorized) + "\n"
		}
		if entries > 0 {
			out += "\n## Recent audit entries\n\n"
			shown := 0
			for i := len(auditLog) - 1; i >= 0 && shown < 10; i-- {
				out += auditLine(auditLog[i])
				shown++
			}
		}
		return out
	}
	cred, ok := Get(address(p))
	if !ok {
		return homeHeader + "Credential not found.\n"
	}
	out := homeHeader + "## Credential " + string(cred.Agent) + "\n\n" +
		"- Owner: " + string(cred.Owner) + "\n" +
		"- Status: " + string(cred.Status) + "\n" +
		"- Active now: " + strconv.FormatBool(IsActive(cred.Agent)) + "\n" +
		"- Per-transaction limit: " + i64(cred.PerTxLimit) + "\n" +
		"- Daily limit: " + i64(cred.DailyLimit) + "\n" +
		"- Spent today: " + i64(cred.SpentToday) + "\n" +
		"- Lifetime authorized: " + i64(cred.TotalAuthorized) + "\n" +
		"- Runtime: " + cred.Runtime + "\n" +
		"- Allowlist only: " + strconv.FormatBool(cred.AllowlistOnly) + "\n"
	if cred.ExpiresAt == 0 {
		out += "- Expires: never\n"
	} else {
		out += "- Expires at (unix): " + i64(cred.ExpiresAt) + "\n"
	}
	if m, ok := allowlist[cred.Agent]; ok && len(m) > 0 {
		out += "\n### Approved recipients\n\n"
		for r := range m {
			out += "- " + string(r) + "\n"
		}
	}
	if m, ok := categoryCaps[cred.Agent]; ok && len(m) > 0 {
		out += "\n### Category daily caps\n\n"
		for cat, capAmt := range m {
			out += "- " + cat + ": cap " + i64(capAmt) +
				", spent today " + i64(CategorySpentToday(cred.Agent, cat)) + "\n"
		}
	}
	if cred.HumanProofHash != "" {
		out += "\n- Human proof: " + cred.HumanProofHash + "\n"
		if cred.HumanProofSig != "" {
			out += "- Human proof signature: present\n"
		} else {
			out += "- Human proof signature: absent\n"
		}
	}
	out += "\n### Audit trail for this agent\n\n"
	shown := 0
	for i := len(auditLog) - 1; i >= 0 && shown < 20; i-- {
		if auditLog[i].Agent == cred.Agent {
			out += auditLine(auditLog[i])
			shown++
		}
	}
	if shown == 0 {
		out += "No spend decisions recorded yet.\n"
	}
	return out
}
