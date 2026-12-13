package cribb

import (
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	maxTokenKeyLen    = 256
	grc20MaxDecimals  = 18
	registryKeyPrefix = "gno.land/r/"
)

const (
	ErrTokenKeyInvalid  Error = "cribb: invalid GRC20 registry key (expected gno.land/r/<path>.<SYMBOL>)"
	ErrTokenBadBalance  Error = "cribb: token reported a negative balance"
	ErrTokenAllowance   Error = "cribb: token allowance granted to the Cribb realm is too small"
	ErrTokenUserBalance Error = "cribb: token balance of the account is too small"
)

// validTokenKey is a syntactic pre-check only; membership is decided by the registry.
func validTokenKey(k string) bool {
	if len(k) <= len(registryKeyPrefix) || len(k) > maxTokenKeyLen {
		return false
	}
	if k[:len(registryKeyPrefix)] != registryKeyPrefix {
		return false
	}
	lastSlash, lastDot := -1, -1
	for i := 0; i < len(k); i++ {
		c := k[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_', c == '-':
		case c == '/':
			lastSlash = i
		case c == '.':
			lastDot = i
		default:
			return false
		}
	}
	// a symbol must follow the last '.', and that '.' must be after the last '/'
	return lastDot > lastSlash+1 && lastDot < len(k)-1
}

type grc20Resolver struct{ cur realm }

func newGRC20Resolver(cur realm) TokenResolver { return grc20Resolver{cur: cur} }

func (r grc20Resolver) Resolve(path string) (CollateralToken, error) {
	if !validTokenKey(path) {
		return nil, ErrTokenKeyInvalid
	}
	tok := grc20reg.Get(path)
	if tok == nil {
		return nil, ErrTokenNotRegistered
	}
	d := tok.GetDecimals()
	if d < 0 || d > grc20MaxDecimals {
		return nil, ErrTokenDecimals
	}
	return &grc20Collateral{cur: r.cur, key: path, tok: tok, dec: uint8(d)}, nil
}

type grc20Collateral struct {
	cur realm
	key string
	tok *grc20.Token
	dec uint8
}

func (c *grc20Collateral) Decimals() uint8 { return c.dec }

// BalanceOf never returns a guess: a negative ledger value aborts the call.
func (c *grc20Collateral) BalanceOf(addr address) uint64 {
	v := c.tok.BalanceOf(addr)
	if v < 0 {
		panic(ErrTokenBadBalance.Error())
	}
	return uint64(v)
}

func toInt64(amount uint64) (int64, error) {
	if amount == 0 {
		return 0, ErrZeroAmount
	}
	if amount > maxInt64 {
		return 0, ErrBadAmount
	}
	return int64(amount), nil
}

func (c *grc20Collateral) TransferFrom(from, to address, amount uint64) error {
	a, err := toInt64(amount)
	if err != nil {
		return err
	}
	// Pre-checks give clean cribb: errors; the registry call below stays the authority.
	if c.tok.BalanceOf(from) < a {
		return ErrTokenUserBalance
	}
	if c.tok.Allowance(from, c.cur.Address()) < a {
		return ErrTokenAllowance
	}
	grc20reg.TransferFrom(0, c.cur, c.key, from, to, a)
	return nil
}

func (c *grc20Collateral) Transfer(to address, amount uint64) error {
	a, err := toInt64(amount)
	if err != nil {
		return err
	}
	if c.tok.BalanceOf(c.cur.Address()) < a {
		return ErrCollateralInsolvent
	}
	grc20reg.Transfer(0, c.cur, c.key, to, a)
	return nil
}