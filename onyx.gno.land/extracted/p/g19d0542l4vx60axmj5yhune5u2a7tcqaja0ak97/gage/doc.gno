// Package gage is the interface between a claim and the Gage registry.
//
// A claim is a small function that checks one property of some code:
//
//	func check(input string) error {
//		xs, err := gage.Ints(input)
//		if err != nil {
//			return nil // undecodable input is not a counterexample
//		}
//		out := mysort.Sort(xs)
//		if !sorted(out) {
//			return errors.New("output is not sorted")
//		}
//		return nil
//	}
//
// A claim realm wraps that function with NewClaim and hands the result to the
// registry. NewClaim puts a panic guard around the function, so a panic inside
// the check (or inside the pure code it tests) is reported as a break instead
// of aborting the transaction. See Claim for the details and the limits.
package gage
