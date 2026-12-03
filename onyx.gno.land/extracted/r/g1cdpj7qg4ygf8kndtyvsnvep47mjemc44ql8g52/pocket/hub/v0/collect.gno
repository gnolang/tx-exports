package hub

import (
	"chain/banker"

	claimable "gno.land/p/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/claimable/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// sourceResult is what one approved source reported for an address.
type sourceResult struct {
	name    string
	pkgPath string
	items   []claimable.Item
	failed  bool
}

// tokenBalance is one registered token the address holds.
type tokenBalance struct {
	key      string
	symbol   string
	decimals int
	amount   int64
}

// account is everything the hub knows about an address. Both the markdown
// page and the JSON API are rendered from it, so they cannot disagree.
type account struct {
	addr    address
	ugnot   int64
	sources []sourceResult
	tokens  []tokenBalance
}

func collectAccount(addr address, hints []string) account {
	return account{
		addr: addr,
		// GetCoin reads one denom. GetCoins would read every denom the address
		// holds, and anyone can send it junk denoms to make this page run out
		// of gas.
		ugnot:   banker.NewReadonlyBanker().GetCoin(addr, "ugnot"),
		sources: collectPending(addr, hints),
		tokens:  collectTokens(addr),
	}
}

func collectPending(addr address, hints []string) []sourceResult {
	out := []sourceResult{}
	sources.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		if !e.approved {
			return false
		}
		items, failed := pendingFrom(e, addr, hints)
		out = append(out, sourceResult{
			name:    safeName(e),
			pkgPath: e.pkgPath,
			items:   items,
			failed:  failed,
		})
		return false
	})
	return out
}

func collectTokens(addr address) []tokenBalance {
	out := []tokenBalance{}
	grc20reg.GetRegistry().Iterate("", "", func(key string, v any) bool {
		tok, ok := v.(*grc20.Token)
		if !ok || tok == nil {
			return false
		}
		if bal := tok.BalanceOf(addr); bal > 0 {
			out = append(out, tokenBalance{
				key:      key,
				symbol:   tok.GetSymbol(),
				decimals: tok.GetDecimals(),
				amount:   bal,
			})
		}
		return false
	})
	return out
}
