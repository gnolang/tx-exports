package leash

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-leash001/allowance"
)

// GetBalance returns owner's vault balance in base units. tokenKey is "ugnot" or a key from the token list.
func GetBalance(owner address, tokenKey string) int64 {
	validToken(tokenKey)
	return balanceOf(owner, tokenKey)
}

// GetAllowance returns the allowance as JSON, with int64 values as strings so JavaScript reads them exactly.
func GetAllowance(agent address, tokenKey string) string {
	v := allowances.Get(allowKey(agent, tokenKey))
	if v == nil {
		panic(ErrNoAllowance)
	}
	a := v.(*Allowance)
	now := time.Now().Unix()
	w := allowance.Roll(a.Window, now, a.PeriodSec)

	recipients := make([]string, len(a.Recipients))
	for i, r := range a.Recipients {
		recipients[i] = strconv.Quote(r.String())
	}
	// Every string field is an address or a listed token key, so Quote is enough to escape it.
	var b strings.Builder
	b.WriteString(`{"owner":` + strconv.Quote(a.Owner.String()))
	b.WriteString(`,"agent":` + strconv.Quote(a.Agent.String()))
	b.WriteString(`,"token":` + strconv.Quote(a.TokenKey))
	b.WriteString(`,"perPeriod":` + quoteInt(a.PerPeriod))
	b.WriteString(`,"periodSec":` + quoteInt(a.PeriodSec))
	b.WriteString(`,"perTxCap":` + quoteInt(a.PerTxCap))
	b.WriteString(`,"expiresAt":` + quoteInt(a.ExpiresAt))
	b.WriteString(`,"recipients":[` + strings.Join(recipients, ",") + `]`)
	b.WriteString(`,"spent":` + quoteInt(w.Spent))
	b.WriteString(`,"remaining":` + quoteInt(allowance.Remaining(w, now, a.PeriodSec, a.PerPeriod)))
	b.WriteString(`,"windowEnd":` + quoteInt(allowance.End(w, now, a.PeriodSec)))
	b.WriteString(`}`)
	return b.String()
}

func quoteInt(n int64) string {
	return `"` + strconv.FormatInt(n, 10) + `"`
}
