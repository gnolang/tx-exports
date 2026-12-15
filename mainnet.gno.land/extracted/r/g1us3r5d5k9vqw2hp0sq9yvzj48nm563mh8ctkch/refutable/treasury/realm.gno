package treasury

import (
	"chain"
	"chain/runtime"
	"strconv"

	rf "gno.land/p/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable"
)

// Author is the paper's author. The author can append responses under
// counter-examples, and that is all: nobody can edit or delete them.
const Author = address("g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch")

var (
	model = Model{}
	book  = rf.NewBook()
)

// SubmitCounterExample claims that `claimID` fails for the parameter set
// `params` (a query string such as "churn=10&grants=250"; missing keys use
// the author's defaults). The realm re-runs the model itself and records the
// counter-example only if the claim really fails. It aborts if the
// parameters are outside the declared domain, the claim holds, or the same
// counter-example is already recorded.
func SubmitCounterExample(cur realm, claimID, params string) string {
	submitter := cur.Previous().Address()
	ce := book.Submit(model, claimID, params, submitter, runtime.ChainHeight())
	chain.Emit("CounterExample",
		"index", strconv.Itoa(ce.Index),
		"claim", ce.ClaimID,
		"params", ce.Params,
		"submitter", submitter.String(),
		"step", strconv.Itoa(ce.FailStep),
	)
	return "verified: claim " + ce.ClaimID + " fails (" + ce.Detail + "); recorded as counter-example #" + strconv.Itoa(ce.Index)
}

// RespondToCounterExample lets the author append a short plain-text note
// under counter-example #index. It cannot change or hide the entry.
func RespondToCounterExample(cur realm, index int, text string) {
	caller := cur.Previous().Address()
	if caller != Author {
		panic("only the author can respond")
	}
	book.Respond(index, caller, runtime.ChainHeight(), text)
	chain.Emit("AuthorResponse", "index", strconv.Itoa(index))
}

// Check is a free, read-only verdict for a claim and parameter set, so
// tools can test a candidate before paying for a transaction. valid is
// false for an unknown claim or parameters outside the declared domain;
// otherwise holds tells whether the claim survives, and detail says why.
func Check(claimID, params string) (valid, holds bool, detail string) {
	c, ok := rf.FindClaim(model, claimID)
	if !ok {
		return false, false, "unknown claim " + strconv.Quote(claimID)
	}
	p, err := rf.ParseStrict(model.Params(), params)
	if err != nil {
		return false, false, err.Error()
	}
	v := c.Check(rf.Run(model, p))
	return true, v.Holds, v.Detail
}

// CounterExampleCount returns how many verified counter-examples exist.
func CounterExampleCount() int { return book.Size() }
