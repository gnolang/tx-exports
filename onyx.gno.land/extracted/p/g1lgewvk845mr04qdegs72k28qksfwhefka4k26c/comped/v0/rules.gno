package comped

// Rule is one check. Check returns nil to pass, or a Refusal. Rules must not
// change the ledger: the policy also runs them for dry runs.
type Rule interface {
	Name() string
	Check(req Request, cfg Config, l *Ledger) *Refusal
}

// RuleFunc turns a function into a Rule, for a project's own checks.
type RuleFunc struct {
	RuleName string
	Fn       func(req Request, cfg Config, l *Ledger) *Refusal
}

func (r RuleFunc) Name() string { return r.RuleName }

func (r RuleFunc) Check(req Request, cfg Config, l *Ledger) *Refusal { return r.Fn(req, cfg, l) }

type rule struct {
	name string
	fn   func(req Request, cfg Config, l *Ledger) *Refusal
}

func (r rule) Name() string                                          { return r.name }
func (r rule) Check(req Request, cfg Config, l *Ledger) *Refusal { return r.fn(req, cfg, l) }

// BuiltinRules returns the rulebook's checks in the order they run: who first
// (cheap, identity), then what, then how much, then grant guards.
func BuiltinRules() []Rule {
	return []Rule{
		rule{"breaker", checkBreaker},
		rule{"blocklist", checkBlocklist},
		rule{"strikes", checkStrikes},
		rule{"new_users_only", checkNewUsers},
		rule{"first_time_only", checkFirstTime},
		rule{"allowed_calls", checkAllowed},
		rule{"no_coins", checkNoCoins},
		rule{"plain_calls_only", checkPlain},
		rule{"one_call_per_tx", checkMsgCount},
		rule{"exact_amount", checkExact},
		rule{"grant_cap", checkGrantCap},
		rule{"one_open_grant", checkOpenGrant},
		rule{"cooldown", checkCooldown},
		rule{"rate_limit", checkRate},
		rule{"identity_budget", checkIdentityBudget},
		rule{"project_budget", checkProjectBudget},
		rule{"reserve_floor", checkReserve},
	}
}

func checkBreaker(req Request, cfg Config, l *Ledger) *Refusal {
	if l.Tripped {
		return refuse(CodeBreaker, "breaker", "paused itself at "+l.TrippedAt.UTC().Format("2006-01-02 15:04 UTC"))
	}
	if l.BreakerWouldTrip(req.Now, cfg.Breaker, req.Amount) {
		return refuse(CodeBreaker, "breaker", "this call would pass the spend limit for the period")
	}
	return nil
}

func checkBlocklist(req Request, cfg Config, l *Ledger) *Refusal {
	if l.IsBlocked(req.Identity) || l.IsBlocked(req.User.String()) {
		return refuse(CodeBlocked, "blocklist", "")
	}
	return nil
}

func checkStrikes(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.MaxStrikes > 0 && l.Strikes(req.Identity, req.Now) >= cfg.MaxStrikes {
		return refuse(CodeStruckOut, "strikes", itoa(int64(cfg.MaxStrikes))+" unused grants")
	}
	return nil
}

func checkNewUsers(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.NewUsersOnly && req.UserBalance > cfg.NewUserMaxBalance {
		return refuse(CodeNotNewUser, "new_users_only", "holds "+itoa(req.UserBalance)+" ugnot")
	}
	return nil
}

func checkFirstTime(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.FirstTimeOnly && l.Seen(req.User) {
		return refuse(CodeNotFirstTime, "first_time_only", "")
	}
	return nil
}

func checkAllowed(req Request, cfg Config, l *Ledger) *Refusal {
	lim, ok := cfg.Allowance(req.Call.PkgPath, req.Call.Func)
	if !ok {
		return refuse(CodeCallNotAllowed, "allowed_calls", req.Call.Key())
	}
	if lim.MaxGas > 0 && req.Call.GasWanted > lim.MaxGas {
		return refuse(CodeGasCap, "allowed_calls", itoa(req.Call.GasWanted)+" > "+itoa(lim.MaxGas))
	}
	if lim.MaxDeposit > 0 && req.Call.Deposit > lim.MaxDeposit {
		return refuse(CodeDepositCap, "allowed_calls", itoa(req.Call.Deposit)+" > "+itoa(lim.MaxDeposit))
	}
	if lim.MaxArgsBytes > 0 && req.Call.ArgsBytes > lim.MaxArgsBytes {
		return refuse(CodeArgsTooLarge, "allowed_calls", itoa(int64(req.Call.ArgsBytes))+" bytes")
	}
	return nil
}

func checkNoCoins(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.NoCoins && req.Call.Send != 0 {
		return refuse(CodeCoinsAttached, "no_coins", itoa(req.Call.Send)+" ugnot")
	}
	return nil
}

func checkPlain(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.PlainOnly && (req.Call.IsRun || req.Call.IsAddPkg) {
		return refuse(CodeNotPlainCall, "plain_calls_only", "")
	}
	return nil
}

func checkMsgCount(req Request, cfg Config, l *Ledger) *Refusal {
	if req.Mode == ModeCosign && cfg.MaxUserMsgs > 0 && req.Call.MsgCount > cfg.MaxUserMsgs {
		return refuse(CodeTooManyMsgs, "one_call_per_tx", itoa(int64(req.Call.MsgCount)))
	}
	return nil
}

// checkExact keeps grants from being worth keeping: the amount may be at most
// the fee the gas needs (with the wallet's margin) plus the storage deposit.
func checkExact(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.GasPriceDen == 0 {
		return nil
	}
	if req.Amount < req.Call.Deposit || req.Call.Deposit < 0 || req.Call.GasWanted <= 0 {
		return refuse(CodeAmountNotExact, "exact_amount", "bad gas or deposit")
	}
	max := cfg.MaxFee(req.Call.GasWanted) + req.Call.Deposit
	if req.Amount > max {
		return refuse(CodeAmountNotExact, "exact_amount", itoa(req.Amount)+" > "+itoa(max))
	}
	return nil
}

func checkGrantCap(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.GrantCap > 0 && req.Amount > cfg.GrantCap {
		return refuse(CodeGrantCap, "grant_cap", itoa(req.Amount)+" > "+itoa(cfg.GrantCap))
	}
	return nil
}

func checkOpenGrant(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.OneOpenGrant && req.Mode == ModeGrant && l.HasLiveGrant(req.Identity, req.Now) {
		return refuse(CodeOpenGrant, "one_open_grant", "")
	}
	return nil
}

func checkCooldown(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.Cooldown <= 0 {
		return nil
	}
	st, ok := l.Identity(req.Identity, req.Now, cfg.Window)
	if ok && st.Covered > 0 && req.Now.Before(st.LastAt.Add(cfg.Cooldown)) {
		return refuse(CodeCooldown, "cooldown", "next at "+st.LastAt.Add(cfg.Cooldown).UTC().Format("15:04:05 UTC"))
	}
	return nil
}

func checkRate(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.MaxCallsPerWindow <= 0 {
		return nil
	}
	st, _ := l.Identity(req.Identity, req.Now, cfg.Window)
	if st.WindowCalls >= cfg.MaxCallsPerWindow {
		return refuse(CodeRateLimit, "rate_limit", itoa(int64(st.WindowCalls))+" calls this window")
	}
	return nil
}

func checkIdentityBudget(req Request, cfg Config, l *Ledger) *Refusal {
	st, _ := l.Identity(req.Identity, req.Now, cfg.Window)
	if cfg.IdentityWindowCap > 0 && st.WindowSpend+req.Amount > cfg.IdentityWindowCap {
		return refuse(CodeIdentityWindow, "identity_budget", itoa(st.WindowSpend)+" spent this window")
	}
	if cfg.IdentityTotalCap > 0 && st.TotalSpend+req.Amount > cfg.IdentityTotalCap {
		return refuse(CodeIdentityTotal, "identity_budget", itoa(st.TotalSpend)+" spent in total")
	}
	return nil
}

func checkProjectBudget(req Request, cfg Config, l *Ledger) *Refusal {
	if cfg.ProjectWindowCap > 0 && l.ProjectWindow(req.Now, cfg.Window)+req.Amount > cfg.ProjectWindowCap {
		return refuse(CodeProjectWindow, "project_budget", "")
	}
	if cfg.ProjectTotalCap > 0 && l.ProjectTotal+req.Amount > cfg.ProjectTotalCap {
		return refuse(CodeProjectTotal, "project_budget", "")
	}
	return nil
}

func checkReserve(req Request, cfg Config, l *Ledger) *Refusal {
	if req.Budget-req.Amount < cfg.ReserveFloor {
		return refuse(CodeReserveFloor, "reserve_floor", "")
	}
	return nil
}
