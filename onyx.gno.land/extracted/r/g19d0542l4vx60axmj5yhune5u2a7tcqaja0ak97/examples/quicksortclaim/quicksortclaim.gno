// Package quicksortclaim is an EXAMPLE Gage claim, deployed by the Gage maintainers
// for demonstration.
package quicksortclaim

import (
	"errors"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/quicksort"
	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Author is the address that stakes behind this claim. Only this address
// can open the claim in the registry.
const Author = address("g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97")

var id uint64

func init(cur realm) {
	id = gage.Register(cross(cur), pg.NewClaim(check, pg.Meta{
		Title:       "Example: quicksort.Sort returns a sorted permutation",
		Property:    "For every list of int64 values, quicksort.Sort returns a list that is in ascending order and contains exactly the same values, each the same number of times, as the input.",
		WhatBreaks:  "Any list for which the output is out of order, has a different length, or has a different count of some value. For example an input whose duplicates get dropped.",
		Target:      "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/quicksort",
		InputFormat: "Comma-separated integers, for example 3,1,2. Up to 64 values.",
	}), Author)
}

// ClaimID returns this claim's id in the registry.
func ClaimID() uint64 { return id }

func check(input string) error {
	xs, err := pg.Ints(input)
	if err != nil || len(xs) > 64 {
		return nil // not a valid input, so not a counterexample
	}
	out := quicksort.Sort(xs)
	if len(out) != len(xs) {
		return errors.New("output has a different length than the input")
	}
	for k := 1; k < len(out); k++ {
		if out[k-1] > out[k] {
			return errors.New("output is not in ascending order")
		}
	}
	count := map[int64]int{}
	for _, x := range xs {
		count[x]++
	}
	for _, x := range out {
		count[x]--
	}
	for _, c := range count {
		if c != 0 {
			return errors.New("output is not a permutation of the input")
		}
	}
	return nil
}

func Render(_ string) string {
	return "# Example claim\n\nThis realm is a Gage claim. Its `check` function is the whole claim: read the source.\n"
}
