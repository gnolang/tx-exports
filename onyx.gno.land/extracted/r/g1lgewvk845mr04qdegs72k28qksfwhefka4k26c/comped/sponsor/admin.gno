package sponsor

import (
	"chain"
	"chain/banker"
	"time"

	comped "gno.land/p/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/v0"
)

// copyConfig returns a deep copy, so a pending change never shares the
// allowed-calls slice with the config in force.
func copyConfig(c comped.Config) comped.Config {
	n := c
	n.Allowed = make([]comped.AllowedCall, len(c.Allowed))
	copy(n.Allowed, c.Allowed)
	return n
}

// change applies an edit to the rulebook. An edit that only tightens is in
// force at once (and is also applied to any change waiting in line). An edit
// that lets anything more through waits for the loosening delay, stacked on
// the change already waiting, if any.
func change(cur realm, what string, fn func(c *comped.Config)) string {
	assertOwner(cur)
	applyPending()
	t := now()
	next := copyConfig(cfg)
	fn(&next)
	if comped.Loosens(cfg, next) {
		base := cfg
		if pendingCfg != nil {
			base = *pendingCfg
		}
		p := copyConfig(base)
		fn(&p)
		pendingCfg = &p
		pendingAt = t.Add(loosenDelay)
		ledger.Note(t, height(), "config", what+" (loosens: takes effect "+pendingAt.UTC().Format("2006-01-02 15:04 UTC")+")")
		return "pending until " + pendingAt.UTC().Format(time.RFC3339)
	}
	cfg = next
	if pendingCfg != nil {
		p := copyConfig(*pendingCfg)
		fn(&p)
		pendingCfg = &p
	}
	ledger.Note(t, height(), "config", what+" (tightens: in force now)")
	return "in force"
}

// SetLimit changes a number in the rulebook. name is one of: grant_cap,
// identity_window_cap, identity_total_cap, max_calls_per_window,
// project_window_cap, project_total_cap, reserve_floor, new_user_max_balance,
// max_strikes, max_user_msgs, fee_margin_pct, breaker_max_spend,
// breaker_max_refusals. 0 turns a cap off.
func SetLimit(cur realm, name string, value int64) string {
	return change(cur, "set "+name+" = "+itoa(value), func(c *comped.Config) {
		switch name {
		case "grant_cap":
			c.GrantCap = value
		case "identity_window_cap":
			c.IdentityWindowCap = value
		case "identity_total_cap":
			c.IdentityTotalCap = value
		case "max_calls_per_window":
			c.MaxCallsPerWindow = int(value)
		case "project_window_cap":
			c.ProjectWindowCap = value
		case "project_total_cap":
			c.ProjectTotalCap = value
		case "reserve_floor":
			c.ReserveFloor = value
		case "new_user_max_balance":
			c.NewUserMaxBalance = value
		case "max_strikes":
			c.MaxStrikes = int(value)
		case "max_user_msgs":
			c.MaxUserMsgs = int(value)
		case "fee_margin_pct":
			c.FeeMarginPct = value
		case "breaker_max_spend":
			c.Breaker.MaxSpend = value
		case "breaker_max_refusals":
			c.Breaker.MaxRefusals = int(value)
		default:
			panic("comped: unknown limit " + name)
		}
	})
}

// SetDuration changes a time setting, in seconds: window, cooldown,
// grant_ttl, breaker_period.
func SetDuration(cur realm, name string, seconds int64) string {
	d := time.Duration(seconds) * time.Second
	return change(cur, "set "+name+" = "+itoa(seconds)+"s", func(c *comped.Config) {
		switch name {
		case "window":
			c.Window = d
		case "cooldown":
			c.Cooldown = d
		case "grant_ttl":
			c.GrantTTL = d
		case "breaker_period":
			c.Breaker.Period = d
		default:
			panic("comped: unknown duration " + name)
		}
	})
}

// SetSwitch turns a rule on or off: no_coins, plain_only, new_users_only,
// first_time_only, require_voucher, one_open_grant.
func SetSwitch(cur realm, name string, on bool) string {
	word := "off"
	if on {
		word = "on"
	}
	return change(cur, "turn "+name+" "+word, func(c *comped.Config) {
		switch name {
		case "no_coins":
			c.NoCoins = on
		case "plain_only":
			c.PlainOnly = on
		case "new_users_only":
			c.NewUsersOnly = on
		case "first_time_only":
			c.FirstTimeOnly = on
		case "require_voucher":
			c.RequireVoucher = on
		case "one_open_grant":
			c.OneOpenGrant = on
		default:
			panic("comped: unknown switch " + name)
		}
	})
}

// AllowCall adds a function to cover, or changes its caps.
func AllowCall(cur realm, pkgPath, fn string, maxGas, maxDeposit int64, maxArgsBytes int) string {
	return change(cur, "allow "+pkgPath+"."+fn, func(c *comped.Config) {
		lim := comped.FuncLimit{MaxGas: maxGas, MaxDeposit: maxDeposit, MaxArgsBytes: maxArgsBytes}
		for i, a := range c.Allowed {
			if a.PkgPath == pkgPath && a.Func == fn {
				c.Allowed[i].Limit = lim
				return
			}
		}
		c.Allowed = append(c.Allowed, comped.AllowedCall{PkgPath: pkgPath, Func: fn, Limit: lim})
	})
}

// DisallowCall stops covering a function. It tightens, so it is in force now.
func DisallowCall(cur realm, pkgPath, fn string) string {
	return change(cur, "disallow "+pkgPath+"."+fn, func(c *comped.Config) {
		out := c.Allowed[:0]
		for _, a := range c.Allowed {
			if !(a.PkgPath == pkgPath && a.Func == fn) {
				out = append(out, a)
			}
		}
		c.Allowed = out
	})
}

// SetLoosenDelay changes how long loosening changes wait. Shortening the
// delay is itself a loosening, so it waits for the current delay.
func SetLoosenDelay(cur realm, seconds int64) string {
	assertOwner(cur)
	d := time.Duration(seconds) * time.Second
	if d >= loosenDelay {
		loosenDelay = d
		ledger.Note(now(), height(), "config", "loosen delay = "+itoa(seconds)+"s (in force now)")
		return "in force"
	}
	panic("comped: shortening the delay is not supported; deploy with the delay you want")
}

// CancelPending drops a change that is waiting for its delay.
func CancelPending(cur realm) {
	assertOwner(cur)
	pendingCfg = nil
	pendingVPK = nil
	ledger.Note(now(), height(), "config", "pending changes cancelled")
}

// ApplyPending puts a waiting change in force once its delay is over. Anyone
// may call it; it does nothing before the time.
func ApplyPending(cur realm) { applyPending() }

// SetVoucherKey sets the voucher signer's ed25519 key (64 hex chars). A new
// key can mint identities, so it waits for the loosening delay, except the
// first key on a realm that has none, and removing the key.
func SetVoucherKey(cur realm, keyHex string) string {
	assertOwner(cur)
	if keyHex == "" {
		voucherPK = nil
		ledger.Note(now(), height(), "config", "voucher key removed")
		return "in force"
	}
	pk := hexKey(keyHex)
	if len(voucherPK) == 0 && ledger.Covered == 0 {
		voucherPK = pk
		ledger.Note(now(), height(), "config", "voucher key set")
		return "in force"
	}
	pendingVPK = pk
	pendingVAt = now().Add(loosenDelay)
	ledger.Note(now(), height(), "config", "new voucher key pending until "+pendingVAt.UTC().Format("2006-01-02 15:04 UTC"))
	return "pending"
}

// SetOperator replaces the relayer's key.
func SetOperator(cur realm, addr address) {
	assertOwner(cur)
	if !addr.IsValid() {
		panic("comped: invalid address")
	}
	operator = addr
	ledger.Note(now(), height(), "role", "operator = "+addr.String())
}

// TransferOwnership names a new owner, who must accept.
func TransferOwnership(cur realm, addr address) {
	assertOwner(cur)
	if !addr.IsValid() {
		panic("comped: invalid address")
	}
	pendingOwner = addr
	ledger.Note(now(), height(), "role", "ownership offered to "+addr.String())
}

// AcceptOwnership completes a transfer.
func AcceptOwnership(cur realm) {
	caller := cur.Previous().Address()
	if pendingOwner == "" || caller != pendingOwner {
		panic("comped: not the pending owner")
	}
	owner = caller
	pendingOwner = ""
	ledger.Note(now(), height(), "role", "owner = "+caller.String())
}

// Pause stops all coverage. The owner or the operator may pause.
func Pause(cur realm) {
	c := cur.Previous().Address()
	if c != owner && c != operator {
		panic("comped: owner or operator only")
	}
	paused = true
	ledger.Note(now(), height(), "pause", "by "+c.String())
}

// Unpause resumes coverage. Owner only.
func Unpause(cur realm) {
	assertOwner(cur)
	paused = false
	ledger.Note(now(), height(), "unpause", "")
}

// ResetBreaker closes the breaker after the owner has looked. Owner only.
func ResetBreaker(cur realm) {
	assertOwner(cur)
	ledger.ResetBreaker(now(), height())
}

// Block cuts off an address ("g1...") or an identity ("id:<hash>").
// The owner or the operator may block.
func Block(cur realm, key string) {
	c := cur.Previous().Address()
	if c != owner && c != operator {
		panic("comped: owner or operator only")
	}
	ledger.Block(key)
	ledger.Note(now(), height(), "block", key)
}

// Unblock lifts a block. Owner only.
func Unblock(cur realm, key string) {
	assertOwner(cur)
	ledger.Unblock(key)
	ledger.Note(now(), height(), "unblock", key)
}

// Withdraw sends ugnot from the budget to the owner, and only to the owner.
func Withdraw(cur realm, amount int64) {
	assertOwner(cur)
	if amount <= 0 {
		panic("comped: amount must be positive")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), owner, chain.Coins{{ugnot, amount}})
	ledger.Note(now(), height(), "withdraw", itoa(amount)+" ugnot to the owner")
}

// Owner, Operator, Paused and Config expose the roles and rulebook to
// other realms and to clients.
func Owner() address    { return owner }
func Operator() address { return operator }
func Paused() bool      { return paused }
func Config() comped.Config {
	return copyConfig(cfg)
}
