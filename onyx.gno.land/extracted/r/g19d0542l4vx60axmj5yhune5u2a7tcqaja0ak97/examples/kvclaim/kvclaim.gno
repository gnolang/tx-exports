// Package kvclaim is an EXAMPLE Gage claim, deployed by the Gage maintainers
// for demonstration.
package kvclaim

import (
	"errors"
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/kv"
	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Author is the address that stakes behind this claim. Only this address
// can open the claim in the registry.
const Author = address("g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97")

var id uint64

func init(cur realm) {
	id = gage.Register(cross(cur), pg.NewClaim(check, pg.Meta{
		Title:       "Example: kv.Parse(kv.Format(x)) == x",
		Property:    "For every list of key/value pairs, formatting the list with kv.Format and parsing the result with kv.Parse gives back exactly the same pairs, in the same order.",
		WhatBreaks:  "A list of pairs that does not survive the round trip: Parse fails on Format's own output, or returns different keys, values or a different number of pairs. Keys and values containing '=', ';' or backslashes are the natural place to look.",
		Target:      "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/kv",
		InputFormat: "One pair per line, key and value separated by a TAB character. Up to 32 lines.",
	}), Author)
}

// ClaimID returns this claim's id in the registry.
func ClaimID() uint64 { return id }

func check(input string) error {
	lines := strings.Split(input, "\n")
	if len(lines) > 32 {
		return nil
	}
	pairs := []kv.Pair{}
	for _, line := range lines {
		f, err := pg.Fields(line, "\t", 2)
		if err != nil {
			return nil // not a valid input
		}
		pairs = append(pairs, kv.Pair{Key: f[0], Value: f[1]})
	}
	got, err := kv.Parse(kv.Format(pairs))
	if err != nil {
		return errors.New("Parse rejected Format's output: " + err.Error())
	}
	if len(got) != len(pairs) {
		return errors.New("round trip changed the number of pairs")
	}
	for k := range pairs {
		if got[k] != pairs[k] {
			return errors.New("round trip changed a pair")
		}
	}
	return nil
}

func Render(_ string) string {
	return "# Example claim\n\nThis realm is a Gage claim. Its `check` function is the whole claim: read the source.\n"
}
