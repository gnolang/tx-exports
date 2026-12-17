package sponsor

import (
	"strconv"
	"strings"

	comped "gno.land/p/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/v0"
)

// Stats returns the ledger and the rules as one JSON object, for web pages
// and bots. Amounts are in ugnot, times in unix seconds, durations in
// seconds. Read it with vm/qeval: Stats().
func Stats() string {
	t := now()
	var b strings.Builder
	j := &jw{b: &b, first: true}
	b.WriteString("{")
	j.str("realm", selfPath)
	j.str("owner", owner.String())
	j.str("operator", operator.String())
	j.boolean("paused", paused)
	j.boolean("breakerOpen", ledger.Tripped)
	j.num("budget", budget())
	j.num("windowSpend", ledger.ProjectWindow(t, cfg.Window))
	j.num("totalSpend", ledger.ProjectTotal)
	j.num("feeSpent", ledger.FeeSpent)
	j.num("depositSpent", ledger.DepositSpent)
	j.num("covered", int64(ledger.Covered))
	j.num("uniqueUsers", int64(ledger.UniqueUsers()))
	j.num("uniqueIdentities", int64(ledger.UniqueIdentities()))
	j.num("confirmed", int64(ledger.Confirmed))
	j.num("attested", int64(ledger.Attested))
	j.num("openGrants", int64(ledger.OpenGrants()))
	j.num("expired", int64(ledger.Expired))
	j.num("refused", int64(ledger.Refused))

	b.WriteString(`,"refusals":{`)
	first := true
	ledger.IterateRefusals(func(c comped.Code, n int) {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(strconv.Quote(string(c)) + ":" + strconv.Itoa(n))
	})
	b.WriteString("}")

	b.WriteString(`,"rules":{`)
	r := &jw{b: &b, first: true}
	b.WriteString(`"allowed":[`)
	for i, a := range cfg.Allowed {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"pkgPath":` + strconv.Quote(a.PkgPath) + `,"func":` + strconv.Quote(a.Func) +
			`,"maxGas":` + itoa(a.Limit.MaxGas) + `,"maxDeposit":` + itoa(a.Limit.MaxDeposit) +
			`,"maxArgsBytes":` + strconv.Itoa(a.Limit.MaxArgsBytes) + "}")
	}
	b.WriteString("]")
	r.first = false
	r.num("grantCap", cfg.GrantCap)
	r.num("window", int64(cfg.Window.Seconds()))
	r.num("identityWindowCap", cfg.IdentityWindowCap)
	r.num("identityTotalCap", cfg.IdentityTotalCap)
	r.num("cooldown", int64(cfg.Cooldown.Seconds()))
	r.num("maxCallsPerWindow", int64(cfg.MaxCallsPerWindow))
	r.num("projectWindowCap", cfg.ProjectWindowCap)
	r.num("projectTotalCap", cfg.ProjectTotalCap)
	r.num("reserveFloor", cfg.ReserveFloor)
	r.boolean("newUsersOnly", cfg.NewUsersOnly)
	r.num("newUserMaxBalance", cfg.NewUserMaxBalance)
	r.boolean("firstTimeOnly", cfg.FirstTimeOnly)
	r.boolean("requireVoucher", cfg.RequireVoucher)
	r.boolean("oneOpenGrant", cfg.OneOpenGrant)
	r.num("grantTTL", int64(cfg.GrantTTL.Seconds()))
	r.num("maxStrikes", int64(cfg.MaxStrikes))
	r.num("breakerPeriod", int64(cfg.Breaker.Period.Seconds()))
	r.num("breakerMaxSpend", cfg.Breaker.MaxSpend)
	r.num("breakerMaxRefusals", int64(cfg.Breaker.MaxRefusals))
	r.num("loosenDelay", int64(loosenDelay.Seconds()))
	r.num("worstCaseUnused", cfg.WorstCaseUnused())
	r.num("worstCaseWindow", cfg.WorstCaseWindow())
	r.num("gasPriceNum", cfg.GasPriceNum)
	r.num("gasPriceDen", cfg.GasPriceDen)
	r.num("feeMarginPct", cfg.FeeMarginPct)
	b.WriteString("}")
	if pendingCfg != nil {
		j.num("pendingAt", pendingAt.Unix())
	}

	b.WriteString(`,"recent":[`)
	for i, e := range ledger.History(20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{")
		e2 := &jw{b: &b, first: true}
		e2.num("at", e.At.Unix())
		e2.num("height", e.Height)
		e2.str("kind", e.Kind)
		e2.str("mode", e.Mode)
		e2.str("user", e.User.String())
		e2.str("call", e.Call)
		e2.num("fee", e.Fee)
		e2.num("deposit", e.Deposit)
		e2.str("code", string(e.Code))
		e2.str("note", e.Note)
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

// jw writes "key":value pairs, with the commas.
type jw struct {
	b     *strings.Builder
	first bool
}

func (j *jw) key(k string) {
	if j.first {
		j.first = false
	} else {
		j.b.WriteString(",")
	}
	j.b.WriteString(strconv.Quote(k) + ":")
}
func (j *jw) str(k, v string)      { j.key(k); j.b.WriteString(strconv.Quote(v)) }
func (j *jw) num(k string, v int64) { j.key(k); j.b.WriteString(strconv.FormatInt(v, 10)) }
func (j *jw) boolean(k string, v bool) {
	j.key(k)
	if v {
		j.b.WriteString("true")
	} else {
		j.b.WriteString("false")
	}
}
