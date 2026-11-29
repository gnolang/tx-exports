// Package keel is a credit layer for autonomous on-chain agents on gno.land.
//
//   - Agents register, post first-loss collateral and build a track record.
//   - A transparent score (0-100, see p/.../keelrate) turns that record into
//     a grade (AAA..C) and an allocation cap.
//   - Depositors pool vUSD in a vault that lends to rated agents, within
//     their caps, and earns the profits they return (share price rises).
//   - Underwriters stake vUSD behind one agent, earn a premium from its
//     profits, and cover the vault if it defaults (after its collateral).
//
// Testnet only. vUSD is a faucet token with no value. Unaudited.
package keel

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"

	kr "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate"
)

const (
	PkgPath  = "gno.land/r/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keel/v1"
	webPath  = "/r/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keel/v1"
	deployer = address("g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm")

	Decimals       = 6
	Unit     int64 = 1_000_000 // 1 vUSD

	FaucetAmount   int64 = 1_000 * Unit
	FaucetCooldown int64 = 1_000 // blocks (~1h on onyx-1)

	MinCollateral int64 = 100 * Unit
	RefExposure   int64 = 1_000 * Unit
	MinDraw       int64 = 10 * Unit
	MinDeposit    int64 = 1 * Unit
	MinStake      int64 = 1 * Unit

	ReserveBps       int64 = 1_000 // vault keeps 10% of assets idle
	WithdrawCooldown int64 = 100   // blocks between request and withdrawal
	UnstakeCooldown  int64 = 200   // blocks for underwriters
	GraceBlocks      int64 = 100   // after the deadline before default
	MinTerm          int64 = 20
	MaxTerm          int64 = 20_000
	AgeFull          int64 = 25_000 // blocks (~1 day) for full age points

	// A settled cycle only counts toward experience, the clean-record bonus
	// and probation if it borrowed >= CountedCapBps of the agent's cap at draw
	// time and was held >= MinTerm blocks. Tiny or instant loans cannot farm
	// a rating.
	CountedCapBps int64 = 2_500

	PremiumBps  int64 = 1_500 // of profit, to the agent's underwriters
	AgentFeeBps int64 = 1_000 // of profit, to the agent

	MaxAgents  = 64
	HistoryLen = 12
	MaxEvents  = 25
	MaxName    = 24
	MaxStrat   = 160
)

// Cycle is one draw-and-return of vault capital by an agent.
type Cycle struct {
	Principal int64
	Returned  int64
	PnL       int64
	Start     int64
	End       int64
	Status    string // "on time" | "late" | "default"
	Counted   bool   // met the size and duration bar for experience
}

// Agent is a registered autonomous agent and its on-chain record.
type Agent struct {
	ID         int
	Addr       address
	Name       string
	Strategy   string
	Demo       bool // seeded by the Keel team: not real usage
	Registered int64

	Collateral int64

	// open position (Principal > 0)
	Principal int64
	DrawnAt   int64
	Deadline  int64
	CapAtDraw int64

	// track record
	Cycles    int // all settled cycles
	Counted   int // cycles that count toward experience (see CountedCapBps)
	Late      int
	Defaults  int
	Deployed  int64
	PnL       int64
	Equity    int64
	Peak      int64
	MaxDD     int64
	Defaulted bool
	FeesEarned int64
	History   []Cycle // last HistoryLen cycles, oldest first

	// underwriting pool behind this agent
	PoolAssets   int64
	PoolShares   int64
	Underwriters int
	PremiumsPaid int64
	CoverPaid    int64
}

// Depositor is a vault position.
type Depositor struct {
	Shares   int64 // includes Pending
	Pending  int64 // shares locked in a withdrawal request
	Quoted   int64 // assets those shares were worth at request time
	UnlockAt int64
}

// Stake is an underwriter position behind one agent.
type Stake struct {
	Shares   int64 // includes Pending
	Pending  int64
	UnlockAt int64
}

type event struct {
	H   int64
	Msg string
}

var (
	admin  address = deployer
	paused bool

	vaultAddr address // this realm's address: holds every vUSD bucket

	agents     = avl.NewTree() // padded id -> *Agent
	agentOf    = avl.NewTree() // address -> id
	depositors = avl.NewTree() // address -> *Depositor
	stakes     = avl.NewTree() // padded id + "/" + address -> *Stake
	faucetAt   = avl.NewTree() // address -> last faucet height
	agentSeq   int

	// vault accounting. Assets are tracked internally, never read from the
	// token balance, so donations cannot move the share price.
	idle          int64
	outstanding   int64
	totalShares   int64
	pendingQuoted int64 // assets owed to queued withdrawals (kept idle)
	grossProfit   int64
	grossLoss     int64
	coverReceived int64
	depositorsN   int

	events []event

	// VUSD is Keel's test dollar (GRC20, 6 decimals). Testnet only, no value.
	VUSD   *grc20.Token
	ledger *grc20.PrivateLedger
)

func init(cur realm) {
	VUSD, ledger = grc20.NewToken("Keel Test Dollar", "vUSD", Decimals, 0, cur)
	vaultAddr = cur.Address()
}

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }
func itoa(v int) string  { return strconv.Itoa(v) }

func mustOK(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func assertNotPaused() {
	if paused {
		panic("keel is paused")
	}
}

func getAgent(id int) *Agent {
	v := agents.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*Agent)
}

func mustAgent(id int) *Agent {
	a := getAgent(id)
	if a == nil {
		panic("unknown agent")
	}
	return a
}

func agentByAddr(addr address) *Agent {
	v := agentOf.Get(addr.String())
	if v == nil {
		return nil
	}
	return getAgent(v.(int))
}

func mustOwnAgent(caller address) *Agent {
	a := agentByAddr(caller)
	if a == nil {
		panic("caller is not a registered agent")
	}
	return a
}

func getDepositor(addr address) *Depositor {
	v := depositors.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Depositor)
}

func stakeKey(id int, addr address) string { return pad(id) + "/" + addr.String() }

func getStake(id int, addr address) *Stake {
	v := stakes.Get(stakeKey(id, addr))
	if v == nil {
		return nil
	}
	return v.(*Stake)
}

func pushEvent(h int64, msg string) {
	events = append(events, event{H: h, Msg: msg})
	if len(events) > MaxEvents {
		events = events[len(events)-MaxEvents:]
	}
}

// TotalAssets is what the vault owns: idle vUSD plus principal lent out.
func TotalAssets() int64 { return idle + outstanding }

// TotalShares is the number of vault shares in existence.
func TotalShares() int64 { return totalShares }

// fmtAmt renders token units as a decimal vUSD amount (2 dp, rounded down).
func fmtAmt(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	whole := v / Unit
	cents := (v % Unit) / 10_000
	ws := i64(whole)
	// thousands separators
	var b strings.Builder
	for i, c := range ws {
		if i > 0 && (len(ws)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(c)
	}
	cs := i64(cents)
	if len(cs) < 2 {
		cs = "0" + cs
	}
	s := b.String() + "." + cs
	if neg {
		return "-" + s
	}
	return s
}

// validName allows 3..24 of [A-Za-z0-9 _-.].
func validName(s string) bool {
	if len(s) < 3 || len(s) > MaxName {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_' || c == '.'
		if !ok {
			return false
		}
	}
	return strings.TrimSpace(s) == s
}

// validStrategy allows up to 160 plain characters, no markdown/HTML syntax.
func validStrategy(s string) bool {
	if len(s) > MaxStrat {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || strings.IndexByte(" .,-_:/%+()'&?!=@", c) >= 0
		if !ok {
			return false
		}
	}
	return true
}

func scoreParams() kr.Params { return kr.Params{AgeFull: AgeFull, RefExposure: RefExposure} }

func (a *Agent) track(h int64) kr.Track {
	return kr.Track{
		Cycles: a.Counted, Late: a.Late, Defaults: a.Defaults,
		Deployed: a.Deployed, PnL: a.PnL, MaxDDBps: a.MaxDD,
		AgeBlocks: h - a.Registered, Collateral: a.Collateral, Outstanding: a.Principal,
	}
}

// breakdown returns the agent's score with every component.
func (a *Agent) breakdown(h int64) kr.Breakdown { return kr.Score(a.track(h), scoreParams()) }

// capOf is the agent's allocation cap at the current vault size.
func (a *Agent) capOf(h int64) int64 {
	if a.Defaulted {
		return 0
	}
	return kr.AllocationCap(a.breakdown(h).Tier, TotalAssets(), a.Collateral)
}

func (a *Agent) overdue(h int64) bool { return a.Principal > 0 && h > a.Deadline }

func (a *Agent) pushCycle(c Cycle) {
	a.History = append(a.History, c)
	if len(a.History) > HistoryLen {
		a.History = a.History[len(a.History)-HistoryLen:]
	}
}

func emit(typ string, kv ...string) { chain.Emit(typ, kv...) }
