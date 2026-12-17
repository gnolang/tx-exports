package comped

import "time"

// FuncLimit is what one allowed function may cost. Zero means no limit.
type FuncLimit struct {
	MaxGas       int64
	MaxDeposit   int64
	MaxArgsBytes int
}

// AllowedCall is one function the project pays for.
type AllowedCall struct {
	PkgPath string
	Func    string
	Limit   FuncLimit
}

func (a AllowedCall) Key() string { return a.PkgPath + "." + a.Func }

// Breaker pauses coverage on its own when spend or refusals inside Period go
// above a limit. Zero limits turn that side off.
type Breaker struct {
	Period      time.Duration
	MaxSpend    int64
	MaxRefusals int
}

// Config holds every setting of a project's rulebook. A zero number or a
// false switch means that rule is off. All window limits share Window.
type Config struct {
	Allowed      []AllowedCall // empty: nothing is covered
	NoCoins      bool          // the covered call may not attach coins
	PlainOnly    bool          // refuse MsgRun and package deploys
	MaxUserMsgs  int           // co-sign: user messages per tx (usually 1)
	GasPriceNum  int64         // fee per gas, as a fraction (mainnet: 1/1000)
	GasPriceDen  int64
	FeeMarginPct int64 // the most a fee may exceed gas x price, in percent (120)

	GrantCap int64 // most ugnot for one covered call

	Window            time.Duration // length of every window below
	IdentityWindowCap int64         // ugnot per identity per window
	IdentityTotalCap  int64         // ugnot per identity, ever
	Cooldown          time.Duration // minimum time between covered calls
	MaxCallsPerWindow int           // covered calls per identity per window
	ProjectWindowCap  int64         // ugnot for the whole project per window
	ProjectTotalCap   int64         // ugnot for the whole project, ever
	ReserveFloor      int64         // the budget never goes below this

	NewUsersOnly       bool  // only addresses holding at most NewUserMaxBalance
	NewUserMaxBalance  int64 // ugnot
	FirstTimeOnly      bool  // one covered call per address, ever
	RequireVoucher     bool  // every request carries a signed voucher
	OneOpenGrant       bool  // one unconfirmed grant per identity
	GrantTTL           time.Duration
	MaxStrikes         int // grants left unused; at this count, no more coverage
	LeftoverCountsSpent bool // unused deposit from a grant still counts as spent

	Breaker Breaker
}

// Allowance returns the limit for a call and whether it is allowed.
func (c Config) Allowance(pkgPath, fn string) (FuncLimit, bool) {
	for _, a := range c.Allowed {
		if a.PkgPath == pkgPath && a.Func == fn {
			return a.Limit, true
		}
	}
	return FuncLimit{}, false
}

// capLooser reports whether moving a cap from old to new lets more through.
// Zero means "no cap", the loosest value.
func capLooser(old, new int64) bool {
	if old == 0 {
		return false
	}
	return new == 0 || new > old
}

// floorLooser reports whether a minimum got smaller (lets more through).
func floorLooser(old, new int64) bool { return new < old }

func switchLooser(old, new bool) bool { return old && !new }

// Loosens reports whether moving from old to new lets any request through
// that old would refuse, or lets one request spend more. A Config that only
// tightens takes effect at once; one that loosens waits for the delay.
func Loosens(old, new Config) bool {
	for _, a := range new.Allowed {
		ol, ok := old.Allowance(a.PkgPath, a.Func)
		if !ok {
			return true
		}
		if capLooser(ol.MaxGas, a.Limit.MaxGas) || capLooser(ol.MaxDeposit, a.Limit.MaxDeposit) ||
			capLooser(int64(ol.MaxArgsBytes), int64(a.Limit.MaxArgsBytes)) {
			return true
		}
	}
	switch {
	case switchLooser(old.NoCoins, new.NoCoins),
		switchLooser(old.PlainOnly, new.PlainOnly),
		capLooser(int64(old.MaxUserMsgs), int64(new.MaxUserMsgs)),
		new.GasPriceNum*old.GasPriceDen > old.GasPriceNum*new.GasPriceDen,
		new.FeeMarginPct > old.FeeMarginPct,
		capLooser(old.GrantCap, new.GrantCap),
		new.Window < old.Window,
		capLooser(old.IdentityWindowCap, new.IdentityWindowCap),
		capLooser(old.IdentityTotalCap, new.IdentityTotalCap),
		new.Cooldown < old.Cooldown,
		capLooser(int64(old.MaxCallsPerWindow), int64(new.MaxCallsPerWindow)),
		capLooser(old.ProjectWindowCap, new.ProjectWindowCap),
		capLooser(old.ProjectTotalCap, new.ProjectTotalCap),
		floorLooser(old.ReserveFloor, new.ReserveFloor),
		switchLooser(old.NewUsersOnly, new.NewUsersOnly),
		old.NewUsersOnly && new.NewUserMaxBalance > old.NewUserMaxBalance,
		switchLooser(old.FirstTimeOnly, new.FirstTimeOnly),
		switchLooser(old.RequireVoucher, new.RequireVoucher),
		switchLooser(old.OneOpenGrant, new.OneOpenGrant),
		new.GrantTTL > old.GrantTTL,
		capLooser(int64(old.MaxStrikes), int64(new.MaxStrikes)),
		switchLooser(old.LeftoverCountsSpent, new.LeftoverCountsSpent),
		new.Breaker.Period < old.Breaker.Period,
		capLooser(old.Breaker.MaxSpend, new.Breaker.MaxSpend),
		capLooser(int64(old.Breaker.MaxRefusals), int64(new.Breaker.MaxRefusals)):
		return true
	}
	return false
}

// MaxFee is the largest fee the rulebook accepts for gas.
func (c Config) MaxFee(gas int64) int64 {
	if c.GasPriceDen == 0 {
		return 0
	}
	base := (gas*c.GasPriceNum + c.GasPriceDen - 1) / c.GasPriceDen
	pct := c.FeeMarginPct
	if pct < 100 {
		pct = 100
	}
	return (base*pct + 99) / 100
}

// WorstCaseUnused is the most one identity can take without ever making the
// call it was covered for: each unused grant becomes a strike when it expires,
// only one grant may be open at a time, and coverage stops at MaxStrikes.
// -1 means the rulebook does not bound it (a needed setting is off).
func (c Config) WorstCaseUnused() int64 {
	if c.GrantCap <= 0 || c.MaxStrikes <= 0 || !c.OneOpenGrant || c.GrantTTL <= 0 {
		return -1
	}
	return c.GrantCap * int64(c.MaxStrikes)
}

// WorstCaseWindow is the most the whole project can spend in one window.
// -1 means unbounded.
func (c Config) WorstCaseWindow() int64 {
	if c.ProjectWindowCap <= 0 {
		return -1
	}
	return c.ProjectWindowCap
}
