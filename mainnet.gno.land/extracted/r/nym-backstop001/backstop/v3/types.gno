package backstop

import (
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-backstop001/solvency/v1"
)

// Global constants (SPEC §10).
const (
	MinPolicy             int64 = 1_000_000 // 1 GNOT
	MinSupply             int64 = 1_000_000 // 1 GNOT
	TriggerTip            int64 = 500_000   // 0.5 GNOT, capped at 1% of pool coins
	MaxPoliciesPerAccount       = 5
	ExpiryBatch                 = 50

	PhaseOpen    = "open"
	PhaseLatched = "latched"
	PhaseSettled = "settled"

	denom = "ugnot"
)

// Params are fixed per listing at registration (no admin, no updates).
// Realms cannot construct each other's struct types, so vaults pick a
// preset by name in Register (see DECISIONS D008).
type Params struct {
	Preset          string
	ThresholdBps    int64
	RateBpsPerYear  int64
	ActivationDelay time.Duration
	Cooldown        time.Duration
	ClaimWindow     time.Duration
	MinDays         int
	MaxDays         int
}

func DefaultParams() Params {
	return Params{
		Preset:          "default",
		ThresholdBps:    5000,
		RateBpsPerYear:  1000,
		ActivationDelay: 24 * time.Hour,
		Cooldown:        72 * time.Hour,
		ClaimWindow:     14 * 24 * time.Hour,
		MinDays:         1,
		MaxDays:         90,
	}
}

// DemoParams shortens the clocks so the full flow fits a live demo.
func DemoParams() Params {
	p := DefaultParams()
	p.Preset = "demo"
	p.ActivationDelay = 60 * time.Second
	p.Cooldown = 120 * time.Second
	p.ClaimWindow = time.Hour
	return p
}

func paramsFor(preset string) Params {
	switch preset {
	case "", "default":
		return DefaultParams()
	case "demo":
		return DemoParams()
	}
	panic("backstop: unknown params preset " + strconv.Quote(preset))
}

// Listing is a registered vault: its mirror ledger and its pool.
type Listing struct {
	Path      string
	Name      string
	Params    Params
	CreatedAt time.Time
	LastHolds int64
	OwesTotal int64
	Ledger    *avl.Tree // address.String() -> int64 (mirrored deposit)
	Snapshots *avl.Tree // address.String() -> int64 (balance at first post-latch touch)
	Depositor int       // number of non-zero ledger entries (display)
	Pool      *Pool
	Recent    []Activity // last few actions, for Render
}

// Pool is the underwriter capital dedicated to one listing.
type Pool struct {
	Phase            string
	Coins            int64 // ugnot owned by this pool inside the Backstop realm
	TotalShares      int64
	Shares           *avl.Tree // address.String() -> int64 (free shares)
	Requests         *avl.Tree // requestKey -> *WithdrawRequest
	OutstandingCover int64
	Accrual          solvency.Accrual
	ExpiryIndex      *avl.Tree // padInt(expiresUnix)+":"+pid -> uint64 policy id
	PolicyCount      int
	LatchedAt        time.Time
	LatchedHeight    int64
	SettledHeight    int64
	TriggeredBy      address
	BackingAtLatch   int64
	LossBps          int64
	PoolRatioBps     int64
	Reserved         int64
	TipPaid          int64
	Claims           int
	PaidOut          int64
}

// WithdrawRequest is an underwriter exit waiting for its cooldown. Its
// shares stay in TotalShares (fully liable) until executed.
type WithdrawRequest struct {
	ID      uint64
	Vault   string
	Owner   address
	Shares  int64
	ReadyAt time.Time
}

// Policy is cover bought by a depositor on one vault.
type Policy struct {
	ID        uint64
	Vault     string
	Owner     address
	Cover     int64
	Premium   int64
	Rate      int64 // accrual rate, needed to remove it from the accumulator
	Start     time.Time
	ActiveAt  time.Time
	ExpiresAt time.Time
	Expired   bool
	Claimed   bool
	Payout    int64
}

func newListing(path, name string, p Params, now time.Time) *Listing {
	return &Listing{
		Path:      path,
		Name:      name,
		Params:    p,
		CreatedAt: now,
		Ledger:    avl.NewTree(),
		Snapshots: avl.NewTree(),
		Pool: &Pool{
			Phase:       PhaseOpen,
			Shares:      avl.NewTree(),
			Requests:    avl.NewTree(),
			ExpiryIndex: avl.NewTree(),
		},
	}
}

func padInt(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func pid(id uint64) string { return padInt(int64(id)) }

func getInt(t *avl.Tree, key string) int64 {
	v := t.Get(key)
	if v == nil {
		return 0
	}
	return v.(int64)
}

func setInt(t *avl.Tree, key string, v int64) {
	if v == 0 {
		t.Remove(key)
		return
	}
	t.Set(key, v)
}

func max64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

// signer is the account that signed this transaction. All user-facing
// actions credit the signer, exactly like the vault hooks do.
func signer() address {
	return unsafe.OriginCaller()
}

// tracked is the sum of every pool's Coins: what Backstop's real balance
// must cover. Coins enter only through takeIn and leave only through payOut.
var tracked int64

// takeIn credits up to `want` ugnot that the signer sent with this
// transaction. Like OnDeposit, it trusts nothing it cannot see: the coins
// must appear as untracked balance on Backstop's own address. This rejects
// a realm that forwards the user's OriginSend without forwarding the coins.
// Returns the amount actually received (<= OriginSend).
func takeIn(cur realm, p *Pool, want int64) int64 {
	sent := unsafe.OriginSend().AmountOf(denom)
	untracked := banker.NewReadonlyBanker().GetCoin(cur.Address(), denom) - tracked
	got := min64(sent, untracked)
	if got < want {
		panic("backstop: coins not received (send them with the call)")
	}
	p.Coins += want
	tracked += want
	return got
}

// payOut sends ugnot owned by pool p to `to`.
func payOut(cur realm, p *Pool, to address, amt int64) {
	if amt <= 0 {
		return
	}
	p.Coins -= amt
	tracked -= amt
	send(cur, to, amt)
}
