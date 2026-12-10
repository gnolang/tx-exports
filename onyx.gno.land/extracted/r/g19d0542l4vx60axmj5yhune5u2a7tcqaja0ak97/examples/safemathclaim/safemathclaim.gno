// Package safemathclaim is an EXAMPLE Gage claim, deployed by the Gage maintainers
// for demonstration.
package safemathclaim

import (
	"errors"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/safemath"
	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Author is the address that stakes behind this claim. Only this address
// can open the claim in the registry.
const Author = address("g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97")

var id uint64

func init(cur realm) {
	id = gage.Register(cross(cur), pg.NewClaim(check, pg.Meta{
		Title:       "Example: safemath.Add never overflows silently",
		Property:    "For every pair of int64 values a and b, safemath.Add(a, b) either returns an error, or returns exactly the mathematical sum a+b. It never returns a wrapped-around result, and it never refuses a sum that fits.",
		WhatBreaks:  "Two numbers for which Add returns a wrong value without an error, or returns an error although the true sum fits in an int64.",
		Target:      "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/examples/safemath",
		InputFormat: "Two integers separated by a comma, for example 9223372036854775807,1",
	}), Author)
}

// ClaimID returns this claim's id in the registry.
func ClaimID() uint64 { return id }

func check(input string) error {
	xs, err := pg.Ints(input)
	if err != nil || len(xs) != 2 {
		return nil
	}
	a, b := xs[0], xs[1]
	sum, addErr := safemath.Add(a, b)

	// Work out independently whether the true sum fits: the signs of a
	// and b differ (it always fits), or the wrapped sum keeps their sign.
	wrapped := a + b
	fits := (a >= 0) != (b >= 0) || (wrapped >= 0) == (a >= 0)

	switch {
	case addErr == nil && !fits:
		return errors.New("Add returned a value although the sum overflows")
	case addErr == nil && sum != wrapped:
		return errors.New("Add returned the wrong sum")
	case addErr != nil && fits:
		return errors.New("Add refused a sum that fits in int64")
	}
	return nil
}

func Render(_ string) string {
	return "# Example claim\n\nThis realm is a Gage claim. Its `check` function is the whole claim: read the source.\n"
}
