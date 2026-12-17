// Package ledgerclaim is an EXAMPLE Gage claim, deployed by the Gage maintainers
// for demonstration.
package ledgerclaim

import (
	"errors"
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/ledger"
	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Author is the address that stakes behind this claim. Only this address
// can open the claim in the registry.
const Author = address("g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97")

var id uint64

func init(cur realm) {
	id = gage.Register(cross(cur), pg.NewClaim(check, pg.Meta{
		Title:       "Example: ledger transfers never change total supply",
		Property:    "Starting from an empty ledger and applying any sequence of mints and transfers, TotalSupply always equals the sum of all balances, a transfer never changes TotalSupply, and no balance is ever negative.",
		WhatBreaks:  "A sequence of operations after which the balances no longer add up to the total supply, a transfer that changes the supply, or an account that ends up below zero.",
		Target:      "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/ledger",
		InputFormat: "Operations separated by ';'. Each is 'm ACCOUNT AMOUNT' (mint) or 't FROM TO AMOUNT' (transfer). Example: m a 10;t a b 4. Up to 64 operations.",
	}), Author)
}

// ClaimID returns this claim's id in the registry.
func ClaimID() uint64 { return id }

func check(input string) error {
	ops := strings.Split(input, ";")
	if len(ops) > 64 {
		return nil
	}
	l := ledger.New()
	seen := []string{}
	note := func(a string) {
		for _, s := range seen {
			if s == a {
				return
			}
		}
		seen = append(seen, a)
	}
	for _, op := range ops {
		f := strings.Fields(op)
		switch {
		case len(f) == 3 && f[0] == "m":
			n, err := pg.Int(f[2])
			if err != nil {
				return nil
			}
			note(f[1])
			l.Mint(f[1], n) // a refused mint is fine; the invariant is checked below
		case len(f) == 4 && f[0] == "t":
			n, err := pg.Int(f[3])
			if err != nil {
				return nil
			}
			note(f[1])
			note(f[2])
			before := l.TotalSupply()
			l.Transfer(f[1], f[2], n)
			if l.TotalSupply() != before {
				return errors.New("a transfer changed the total supply")
			}
		default:
			return nil // not a valid operation list
		}
		if l.Sum() != l.TotalSupply() {
			return errors.New("balances do not add up to the total supply")
		}
		for _, a := range seen {
			if l.BalanceOf(a) < 0 {
				return errors.New("account " + a + " has a negative balance")
			}
		}
	}
	return nil
}

func Render(_ string) string {
	return "# Example claim\n\nThis realm is a Gage claim. Its `check` function is the whole claim: read the source.\n"
}
