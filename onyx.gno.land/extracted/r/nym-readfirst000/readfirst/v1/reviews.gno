package readfirst

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-readfirst000/review/v0"
)

// Request is a funded review of one package path.
type Request struct {
	ID        uint64
	Path      string
	Requester address
	Note      string
	Funds     int64
	Funders   []funding
	CreatedAt time.Time
	Round     *round // nil until drawn
	Closed    bool
	Outcome   review.Verdict // NoVerdict when the reviewers did not agree
	CodeHash  string
	ClosedAt  time.Time
}

type funding struct {
	Addr   address
	Amount int64
}

func getRequest(id uint64) *Request {
	v := requests.Get(pad(id))
	ok := v != nil
	if !ok {
		panic("unknown request " + strconv.FormatUint(id, 10))
	}
	return v.(*Request)
}

func validateText(s string, max int, what string) {
	if len(s) > max {
		panic(what + " is limited to " + strconv.Itoa(max) + " bytes")
	}
}

// RequestReview opens a review of a package path and funds it with the
// attached ugnot. Anyone can request: an author who wants the gnoweb
// notice lifted, or a user who wants to know what a realm does before
// sending it coins.
func RequestReview(cur realm, pkgpath, note string) uint64 {
	amount := sent(cur)
	if err := review.ValidatePkgPath(pkgpath); err != nil {
		panic(err.Error())
	}
	validateText(note, 500, "note")
	if amount <= 0 {
		panic("send ugnot to fund the review")
	}
	rec := getRecord(pkgpath)
	if rec == nil {
		rec = &Record{Path: pkgpath}
		records.Set(pkgpath, rec)
	}
	switch rec.Status {
	case StatusNone, StatusConcerns, StatusInvalid, StatusRevoked:
	default:
		panic("this path is already " + rec.Status.String())
	}
	caller := cur.Previous().Address()
	lastRequestID++
	req := &Request{
		ID: lastRequestID, Path: pkgpath, Requester: caller, Note: note,
		Funds: amount, Funders: []funding{{caller, amount}}, CreatedAt: time.Now(),
	}
	requests.Set(pad(req.ID), req)
	rec.Status = StatusRequested
	rec.RequestID = req.ID
	entropy = mix(entropy, "request", pkgpath, caller.String())
	log("review #" + strconv.FormatUint(req.ID, 10) + " requested for " + pkgpath)
	totalDeposited += amount
	chain.Emit("ReviewRequested", "id", strconv.FormatUint(req.ID, 10), "path", pkgpath, "amount", strconv.FormatInt(amount, 10))
	return req.ID
}

// Fund adds the attached ugnot to a request that has not been drawn yet.
func Fund(cur realm, id uint64) {
	amount := sent(cur)
	if amount <= 0 {
		panic("send ugnot to fund the review")
	}
	req := getRequest(id)
	if req.Round != nil || req.Closed {
		panic("this request is no longer open for funding")
	}
	caller := cur.Previous().Address()
	req.Funds += amount
	req.Funders = append(req.Funders, funding{caller, amount})
	totalDeposited += amount
	chain.Emit("ReviewFunded", "id", strconv.FormatUint(id, 10), "amount", strconv.FormatInt(amount, 10))
}

// CancelRequest withdraws a request before its draw. Every funder gets
// its ugnot back through Claim.
func CancelRequest(cur realm, id uint64) {
	noCoins(cur)
	req := getRequest(id)
	if cur.Previous().Address() != req.Requester {
		panic("only the requester can cancel")
	}
	if req.Round != nil || req.Closed {
		panic("too late to cancel")
	}
	for _, f := range req.Funders {
		credit(f.Addr, f.Amount)
	}
	req.Closed = true
	req.ClosedAt = time.Now()
	getRecord(req.Path).Status = StatusNone
	log("review #" + strconv.FormatUint(id, 10) + " cancelled")
	chain.Emit("ReviewCancelled", "id", strconv.FormatUint(id, 10))
}

// Draw seats the reviewers of a funded request. Anyone can call it once
// DrawDelay has passed since the request. Requesters, funders and the
// owner of a g1 namespace are never drawn for their own package.
func Draw(cur realm, id uint64) {
	noCoins(cur)
	req := getRequest(id)
	p := Network()
	switch {
	case req.Closed || req.Round != nil:
		panic("this request is already drawn or closed")
	case req.Funds < p.MinFee:
		panic("the request needs at least " + gnotStr(p.MinFee))
	case time.Now().Before(req.CreatedAt.Add(p.DrawDelay)):
		panic("too early to draw")
	}
	exclude := []address{req.Requester}
	for _, f := range req.Funders {
		exclude = append(exclude, f.Addr)
	}
	if o := namespaceOwner(req.Path); o != "" {
		exclude = append(exclude, o)
	}
	seats := review.Draw(eligible(exclude), p.Seats, seed("review", id))
	if seats == nil {
		panic("not enough eligible reviewers yet")
	}
	req.Round = newRound(seats)
	getRecord(req.Path).Status = StatusInReview
	log("review #" + strconv.FormatUint(id, 10) + ": reviewers drawn")
	chain.Emit("ReviewDrawn", "id", strconv.FormatUint(id, 10))
}

// CommitReview records a reviewer's sealed verdict: the hash returned by
// review.ReviewCommit(id, you, verdict, codeHash, checklist, salt).
func CommitReview(cur realm, id uint64, hash string) {
	noCoins(cur)
	req := getRequest(id)
	if req.Round == nil || req.Closed {
		panic("this request is not in review")
	}
	req.Round.commit(cur.Previous().Address(), hash)
	chain.Emit("ReviewCommitted", "id", strconv.FormatUint(id, 10), "reviewer", cur.Previous().Address().String())
}

// RevealReview opens a reviewer's verdict. verdict is clear, concerns or
// invalid; codeHash is the hash of the package files (see the how page);
// checklist has one y, n or - per check; note sums up the findings.
func RevealReview(cur realm, id uint64, verdict, codeHash, checklist, note, salt string) {
	noCoins(cur)
	req := getRequest(id)
	if req.Round == nil || req.Closed {
		panic("this request is not in review")
	}
	v, err := review.ParseVerdict(verdict)
	if err != nil || !v.IsReviewVerdict() {
		panic("verdict must be clear, concerns or invalid")
	}
	if err := review.ValidateCodeHash(codeHash); err != nil {
		panic(err.Error())
	}
	if err := review.ValidateChecklist(v, checklist); err != nil {
		panic(err.Error())
	}
	if err := review.ValidateSalt(salt); err != nil {
		panic(err.Error())
	}
	validateText(note, 1000, "note")
	caller := cur.Previous().Address()
	s := req.Round.seatOf(caller)
	if s == nil {
		panic("you do not hold a seat in this round")
	}
	expected := review.ReviewCommit(id, caller, v, codeHash, checklist, salt)
	req.Round.reveal(caller, expected, s, v, codeHash, checklist, note, salt)
	chain.Emit("ReviewRevealed", "id", strconv.FormatUint(id, 10), "reviewer", caller.String(), "verdict", v.String())
}

// FinalizeReview closes a review once its round is done. Anyone can call
// it. The reviewers who formed the decision share the fee, less the
// protocol share; seats that stayed silent lose MissBps of their stake to
// the same pool. Without a decision, funders get their ugnot back.
func FinalizeReview(cur realm, id uint64) {
	noCoins(cur)
	req := getRequest(id)
	if req.Round == nil || req.Closed {
		panic("this request is not in review")
	}
	if !req.Round.done() {
		panic("the round is still in its " + req.Round.phase() + " phase")
	}
	p := Network()
	decision, ok, majority, missed := req.Round.close(p.Quorum)
	rec := getRecord(req.Path)
	req.Closed = true
	req.ClosedAt = time.Now()
	idStr := strconv.FormatUint(id, 10)

	if !ok {
		// No decision: give the fee back, and the missed stake with it.
		for _, f := range req.Funders {
			credit(f.Addr, f.Amount+missed*f.Amount/req.Funds)
		}
		credit(req.Requester, missed-sumShares(missed, req))
		rec.Status = StatusNone
		log("review #" + idStr + " closed without a decision")
		chain.Emit("ReviewFinalized", "id", idStr, "outcome", "none")
		return
	}

	protocol := bpsOf(req.Funds, p.ProtocolBps)
	credit(treasury, protocol)
	totalProtocol += protocol
	split(req.Funds-protocol+missed, majority)

	req.Outcome = decision.Verdict
	req.CodeHash = decision.CodeHash
	rec.CodeHash = decision.CodeHash
	switch decision.Verdict {
	case review.Clear:
		rec.Status = StatusCleared
		rec.ClearedAt = time.Now()
		rec.LiableUntil = rec.ClearedAt.Add(p.Liability)
		rec.Clearers = majority
	case review.Concerns:
		rec.Status = StatusConcerns
		rec.Clearers = nil
	default:
		rec.Status = StatusInvalid
		rec.Clearers = nil
	}
	log("review #" + idStr + ": " + req.Path + " is " + rec.Status.String())
	chain.Emit("ReviewFinalized", "id", idStr, "path", req.Path, "outcome", decision.Verdict.String(), "codeHash", decision.CodeHash)
}

func sumShares(missed int64, req *Request) int64 {
	var total int64
	for _, f := range req.Funders {
		total += missed * f.Amount / req.Funds
	}
	return total
}
