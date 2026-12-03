package resolver_counter

import (
	vinalize "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
	target "gno.land/r/g1pymrz428hx9fwat04ahwxe9y9hlvetjw7y0p2t/verdict_counter"
)

// A resolver realm for Vinalize external_report markets. It watches the
// verdict_counter realm and reports the outcome of a linked market. Anyone may
// call Trigger; the Vinalize realm enforces the rest: the report must come
// from this package path, land on or after the close height, name a valid
// outcome, and the first report wins permanently.
//
// The rule is fixed by this published package and package publishing is
// immutable, so markets referencing this path cannot have their rule changed
// after creation. Resolve YES when the counter has reached the threshold given
// to Trigger; otherwise NO.

func Trigger(cur realm, marketID uint64, threshold int64) {
	if target.Count() >= threshold {
		vinalize.Report(cross(cur), marketID, "yes")
	} else {
		vinalize.Report(cross(cur), marketID, "no")
	}
}

func Render(path string) string {
	return "Reports to Vinalize: YES when verdict_counter.Count() has reached the threshold passed to Trigger, NO otherwise."
}
