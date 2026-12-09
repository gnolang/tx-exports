package wardline

// WardLine: Deterministic Session-Key & Guardrail Treasury for AI Agents.
//
// An owner controls a treasury and issues scoped "session keys" to AI agents.
// Every agent action is checked against deterministic guardrails (per-tx cap,
// per-session allowance, expiry, allowlist, pause switch) before any state
// changes or coins move. Validation is split into pure `check*` functions (no
// realm access, unit-testable) so the same rules run in production and tests.

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

const ugnotDenom = "ugnot"

// Session is a scoped, revocable capability delegated to one agent address.
type Session struct {
	Name      string
	Agent     address
	Allowance int64 // remaining spendable ugnot
	Spent     int64
	MaxPerTx  int64
	Expiry    int64 // block height after which the key is dead (0 = never)
	ReadOnly  bool
	Active    bool
}

// Payout is an immutable audit record of value leaving the treasury.
type Payout struct {
	Session string
	To      address
	Amount  int64
	Memo    string
}

var (
	initialized      bool
	owner            address
	paused           bool
	globalMaxPerTx   int64
	allowlistEnabled bool
	allowlist        = map[address]bool{}
	sessions         = map[string]*Session{}
	treasury         int64 // ugnot held on behalf of the realm
	totalDeposited   int64
	totalSpent       int64
	payouts          []Payout
)

func caller() address {
	return unsafe.PreviousRealm().Address()
}

// ---------------------------------------------------------------------------
// Pure checks: no realm access, so they panic identically in prod and tests.
// ---------------------------------------------------------------------------

func checkOwner(callerAddr address) {
	if !initialized || callerAddr != owner {
		panic("wardline: caller is not the owner")
	}
}

func checkPositive(amount int64) {
	if amount <= 0 {
		panic("wardline: amount must be positive")
	}
}

func getActiveSession(name string) *Session {
	s := sessions[name]
	if s == nil || !s.Active {
		panic("wardline: unknown or inactive session")
	}
	return s
}

func checkSpend(callerAddr address, name string, to address, amount int64) *Session {
	if paused {
		panic("wardline: treasury paused")
	}
	s := getActiveSession(name)
	if callerAddr != s.Agent {
		panic("wardline: caller is not the session agent")
	}
	if s.ReadOnly {
		panic("wardline: session is read-only")
	}
	if s.Expiry != 0 && runtime.ChainHeight() > s.Expiry {
		panic("wardline: session expired")
	}
	checkPositive(amount)
	if amount > globalMaxPerTx {
		panic("wardline: exceeds global per-tx cap")
	}
	if amount > s.MaxPerTx {
		panic("wardline: exceeds session per-tx cap")
	}
	if amount > s.Allowance {
		panic("wardline: exceeds session allowance")
	}
	if amount > treasury {
		panic("wardline: insufficient treasury")
	}
	if allowlistEnabled && !allowlist[to] {
		panic("wardline: recipient not allowlisted")
	}
	return s
}

func checkWithdraw(callerAddr address, amount int64) {
	checkOwner(callerAddr)
	checkPositive(amount)
	if amount > treasury {
		panic("wardline: insufficient treasury")
	}
}

func checkAddSession(name string, agent address, allowance, maxPerTx int64) {
	if name == "" {
		panic("wardline: empty session name")
	}
	if agent.String() == "" {
		panic("wardline: empty agent address")
	}
	if _, ok := sessions[name]; ok {
		panic("wardline: session already exists")
	}
	if allowance < 0 || maxPerTx < 0 {
		panic("wardline: negative allowance or cap")
	}
}

// ---------------------------------------------------------------------------
// Single interaction point: move native ugnot from this realm's address.
// Called only after checks and state effects, so a panic here reverts the tx.
// ---------------------------------------------------------------------------

func sendFromRealm(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	from := unsafe.CurrentRealm().Address()
	b.SendCoins(from, to, chain.NewCoins(chain.NewCoin(ugnotDenom, amount)))
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

func initOnce(callerAddr address) {
	if initialized {
		panic("wardline: already initialized")
	}
	owner = callerAddr
	initialized = true
	globalMaxPerTx = 1_000_000_000 // 1000 GNOT default per-tx cap
}

func Init(cur realm) {
	initOnce(caller())
}

// ---------------------------------------------------------------------------
// Treasury
// ---------------------------------------------------------------------------

// Deposit credits ugnot sent to the realm in the current call.
func Deposit(cur realm) {
	for _, c := range unsafe.OriginSend() {
		if c.Denom == ugnotDenom {
			treasury += c.Amount
			totalDeposited += c.Amount
		}
	}
}

// Withdraw lets the owner pull treasury funds to an address.
func Withdraw(cur realm, to address, amount int64, memo string) {
	checkWithdraw(caller(), amount)
	// effects
	treasury -= amount
	payouts = append(payouts, Payout{Session: "<owner>", To: to, Amount: amount, Memo: memo})
	// interaction last
	sendFromRealm(cur, to, amount)
}

// ---------------------------------------------------------------------------
// Guardrails (owner only)
// ---------------------------------------------------------------------------

func SetGuardrails(cur realm, maxPerTx int64, enableAllowlist bool) {
	checkOwner(caller())
	if maxPerTx < 0 {
		panic("wardline: negative cap")
	}
	globalMaxPerTx = maxPerTx
	allowlistEnabled = enableAllowlist
}

func SetAllowlist(cur realm, addr address, allowed bool) {
	checkOwner(caller())
	allowlist[addr] = allowed
}

func Pause(cur realm) {
	checkOwner(caller())
	paused = true
}

func Unpause(cur realm) {
	checkOwner(caller())
	paused = false
}

func TransferOwnership(cur realm, newOwner address) {
	checkOwner(caller())
	if newOwner.String() == "" {
		panic("wardline: empty owner")
	}
	owner = newOwner
}

// ---------------------------------------------------------------------------
// Session keys (owner only)
// ---------------------------------------------------------------------------

func AddSession(cur realm, name string, agent address, allowance, maxPerTx, expiry int64, readOnly bool) {
	checkOwner(caller())
	checkAddSession(name, agent, allowance, maxPerTx)
	sessions[name] = &Session{
		Name:      name,
		Agent:     agent,
		Allowance: allowance,
		MaxPerTx:  maxPerTx,
		Expiry:    expiry,
		ReadOnly:  readOnly,
		Active:    true,
	}
}

func RevokeSession(cur realm, name string) {
	checkOwner(caller())
	s := getActiveSession(name)
	s.Active = false
}

func TopUpSession(cur realm, name string, extra int64) {
	checkOwner(caller())
	s := getActiveSession(name)
	checkPositive(extra)
	s.Allowance += extra
}

// ---------------------------------------------------------------------------
// Agent action (session key)
// ---------------------------------------------------------------------------

// Spend is the guarded action an AI agent performs through its session key.
// All checks run before any state mutation; the coin transfer is the last step.
func Spend(cur realm, name string, to address, amount int64, memo string) {
	s := checkSpend(caller(), name, to, amount)
	// effects
	s.Allowance -= amount
	s.Spent += amount
	treasury -= amount
	totalSpent += amount
	payouts = append(payouts, Payout{Session: name, To: to, Amount: amount, Memo: memo})
	// interaction last
	sendFromRealm(cur, to, amount)
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

func sortedSessionNames() []string {
	names := make([]string, 0, len(sessions))
	for n := range sessions {
		names = append(names, n)
	}
	for i := 1; i < len(names); i++ {
		for j := i; j > 0 && names[j-1] > names[j]; j-- {
			names[j-1], names[j] = names[j], names[j-1]
		}
	}
	return names
}

func renderSession(s *Session) string {
	out := "\n## session " + s.Name + "\n"
	out += "- agent: " + s.Agent.String() + "\n"
	out += "- active: " + strconv.FormatBool(s.Active) + "\n"
	out += "- read_only: " + strconv.FormatBool(s.ReadOnly) + "\n"
	out += "- allowance: " + strconv.FormatInt(s.Allowance, 10) + "\n"
	out += "- spent: " + strconv.FormatInt(s.Spent, 10) + "\n"
	out += "- max_per_tx: " + strconv.FormatInt(s.MaxPerTx, 10) + "\n"
	out += "- expiry: " + strconv.FormatInt(s.Expiry, 10) + "\n"
	return out
}

// Render implements the realm's web view.
func Render(path string) string {
	if len(path) >= 8 && path[:8] == "session/" {
		name := path[8:]
		s := sessions[name]
		if s == nil {
			return "# WardLine\n\nsession not found: " + name + "\n"
		}
		return "# WardLine session\n" + renderSession(s)
	}

	if path == "payouts" {
		out := "# WardLine payouts\n"
		for _, p := range payouts {
			out += "- " + p.Session + " -> " + p.To.String() + " : " +
				strconv.FormatInt(p.Amount, 10) + " ugnot (" + p.Memo + ")\n"
		}
		return out
	}

	out := "# WardLine Treasury\n"
	out += "\nDeterministic session-key & guardrail treasury for AI agents.\n"
	out += "\n- owner: " + owner.String() + "\n"
	out += "- paused: " + strconv.FormatBool(paused) + "\n"
	out += "- treasury: " + strconv.FormatInt(treasury, 10) + " ugnot\n"
	out += "- total_deposited: " + strconv.FormatInt(totalDeposited, 10) + "\n"
	out += "- total_spent: " + strconv.FormatInt(totalSpent, 10) + "\n"
	out += "- global_max_per_tx: " + strconv.FormatInt(globalMaxPerTx, 10) + "\n"
	out += "- allowlist_enabled: " + strconv.FormatBool(allowlistEnabled) + "\n"
	out += "- sessions: " + strconv.Itoa(len(sessions)) + "\n"
	out += "- payouts: " + strconv.Itoa(len(payouts)) + "\n"
	for _, n := range sortedSessionNames() {
		out += renderSession(sessions[n])
	}
	return out
}
