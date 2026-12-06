// Package policy defines merge policies for Redline merge requests.
//
// Policies live in a /p/ package so they are immutable once deployed: a
// repo that says "2-of-3 reviewers" cannot have that rule silently
// rewritten by a realm upgrade. A repo picks one at CreateRepo (or with the
// owner-only SetPolicy); Merge calls CanMerge and Review calls IsReviewer.
//
//	OwnerOnly(owner)            only the owner merges; the owner is the reviewer
//	NOfM(reviewers, n)          >= n distinct approvals, no rejection
//	Unanimous(reviewers)        every reviewer approved, no rejection
//	Timelock(blocks, inner)     wait `blocks` blocks after the last change, then inner
//	TimelockSeconds(s, inner)   wait `s` seconds (block time), then inner
//	AllOf(p, q, ...)            every policy passes (renamed from All in Phase 2)
package policy

import (
	"strconv"
	"strings"
)

// MRView is the read-only view of a merge request a policy decides on.
type MRView struct {
	Repo       string
	Owner      address   // repo owner
	Author     address   // who opened the MR
	Merger     address   // who is trying to merge now
	Approvals  []address // distinct approving reviewers
	Rejects    []address // distinct rejecting reviewers
	OpenedAt   int64     // block height of the MR's last content change
	Now        int64     // current block height
	OpenedTime int64     // unix seconds of the MR's last content change
	NowTime    int64     // current block time, unix seconds
}

// Policy decides whether a merge request may be merged.
type Policy interface {
	CanMerge(v MRView) (bool, string)
	// IsReviewer reports whether a's review counts under this policy.
	IsReviewer(a address) bool
	String() string
}

// ---- OwnerOnly

type ownerOnly struct{ owner address }

// OwnerOnly allows only `owner` to merge.
func OwnerOnly(owner address) Policy { return ownerOnly{owner} }

func (p ownerOnly) CanMerge(v MRView) (bool, string) {
	if v.Merger != p.owner {
		return false, "only " + p.owner.String() + " can merge"
	}
	return true, "merger is the owner"
}

func (p ownerOnly) IsReviewer(a address) bool { return a == p.owner }

func (p ownerOnly) String() string { return "owner(" + p.owner.String() + ")" }

// ---- reviewer sets

type reviewerSet []address

func newSet(rs []address) reviewerSet {
	out := make(reviewerSet, 0, len(rs))
	for _, r := range rs {
		if !reviewerSet(out).has(r) {
			out = append(out, r)
		}
	}
	return out
}

func (s reviewerSet) has(a address) bool {
	for _, r := range s {
		if r == a {
			return true
		}
	}
	return false
}

// count returns distinct approvals from the set and the first rejecting
// member ("" if none).
func (s reviewerSet) count(v MRView) (int, address) {
	seen := map[address]bool{}
	ok := 0
	for _, a := range v.Approvals {
		if s.has(a) && !seen[a] {
			seen[a] = true
			ok++
		}
	}
	for _, a := range v.Rejects {
		if s.has(a) {
			return ok, a
		}
	}
	return ok, ""
}

func (s reviewerSet) String() string {
	parts := make([]string, len(s))
	for i, r := range s {
		parts[i] = r.String()
	}
	return strings.Join(parts, ",")
}

// ---- NOfM

type nOfM struct {
	reviewers reviewerSet
	n         int
}

// NOfM requires at least n approvals from the reviewer set and no
// rejection from it. Anyone may press merge once that holds.
func NOfM(reviewers []address, n int) Policy {
	rs := newSet(reviewers)
	if n < 1 || n > len(rs) {
		panic("policy: NOfM needs 1 <= n <= distinct reviewers")
	}
	return nOfM{rs, n}
}

func (p nOfM) CanMerge(v MRView) (bool, string) {
	ok, rej := p.reviewers.count(v)
	if rej != "" {
		return false, "rejected by reviewer " + rej.String()
	}
	msg := strconv.Itoa(ok) + " of " + strconv.Itoa(p.n) + " required approvals"
	return ok >= p.n, msg
}

func (p nOfM) IsReviewer(a address) bool { return p.reviewers.has(a) }

func (p nOfM) String() string {
	return strconv.Itoa(p.n) + "-of-" + strconv.Itoa(len(p.reviewers)) + "(" + p.reviewers.String() + ")"
}

// ---- Unanimous

type unanimous struct{ reviewers reviewerSet }

// Unanimous requires an approval from every reviewer and no rejection.
func Unanimous(reviewers []address) Policy {
	rs := newSet(reviewers)
	if len(rs) == 0 {
		panic("policy: Unanimous needs at least one reviewer")
	}
	return unanimous{rs}
}

func (p unanimous) CanMerge(v MRView) (bool, string) {
	ok, rej := p.reviewers.count(v)
	if rej != "" {
		return false, "rejected by reviewer " + rej.String()
	}
	msg := strconv.Itoa(ok) + " of " + strconv.Itoa(len(p.reviewers)) + " reviewers approved (unanimous)"
	return ok == len(p.reviewers), msg
}

func (p unanimous) IsReviewer(a address) bool { return p.reviewers.has(a) }

func (p unanimous) String() string { return "unanimous(" + p.reviewers.String() + ")" }

// ---- Timelock

type timelock struct {
	wait    int64
	seconds bool // wait is in seconds of block time, else in blocks
	inner   Policy
}

// Timelock requires `blocks` blocks to pass since the MR's last content
// change (open, new source commits, resolution), then defers to inner.
func Timelock(blocks int64, inner Policy) Policy {
	if blocks < 0 || inner == nil {
		panic("policy: Timelock needs blocks >= 0 and an inner policy")
	}
	return timelock{blocks, false, inner}
}

// TimelockSeconds is Timelock measured in seconds of block time.
func TimelockSeconds(seconds int64, inner Policy) Policy {
	if seconds < 0 || inner == nil {
		panic("policy: TimelockSeconds needs seconds >= 0 and an inner policy")
	}
	return timelock{seconds, true, inner}
}

func (p timelock) CanMerge(v MRView) (bool, string) {
	if p.seconds {
		if waited := v.NowTime - v.OpenedTime; waited < p.wait {
			return false, "timelock: " + strconv.FormatInt(p.wait-waited, 10) + " more seconds"
		}
	} else if waited := v.Now - v.OpenedAt; waited < p.wait {
		return false, "timelock: " + strconv.FormatInt(p.wait-waited, 10) + " more blocks"
	}
	return p.inner.CanMerge(v)
}

func (p timelock) IsReviewer(a address) bool { return p.inner.IsReviewer(a) }

func (p timelock) String() string {
	unit := ""
	if p.seconds {
		unit = "s"
	}
	return "timelock(" + strconv.FormatInt(p.wait, 10) + unit + "," + p.inner.String() + ")"
}

// ---- AllOf

type allOf struct{ ps []Policy }

// AllOf passes only if every policy passes; the first failure's reason is
// returned. A review counts if it counts for any of the policies.
func AllOf(ps ...Policy) Policy {
	if len(ps) == 0 {
		panic("policy: AllOf needs at least one policy")
	}
	cp := make([]Policy, len(ps))
	copy(cp, ps)
	return allOf{cp}
}

func (p allOf) CanMerge(v MRView) (bool, string) {
	reasons := make([]string, 0, len(p.ps))
	for _, q := range p.ps {
		ok, why := q.CanMerge(v)
		if !ok {
			return false, why
		}
		reasons = append(reasons, why)
	}
	return true, strings.Join(reasons, "; ")
}

func (p allOf) IsReviewer(a address) bool {
	for _, q := range p.ps {
		if q.IsReviewer(a) {
			return true
		}
	}
	return false
}

func (p allOf) String() string {
	parts := make([]string, len(p.ps))
	for i, q := range p.ps {
		parts[i] = q.String()
	}
	return "allof(" + strings.Join(parts, ",") + ")"
}

// ---- spec parsing (CreateRepo / SetPolicy argument)

// Parse builds a policy from a compact spec:
//
//	""  or "owner"             -> OwnerOnly(owner)
//	"nofm:2:g1a,g1b,g1c"       -> NOfM([g1a g1b g1c], 2)
//	"unanimous:g1a,g1b"        -> Unanimous([g1a g1b])
//	"timelock:100:<spec>"      -> Timelock(100 blocks, <spec>)
//	"timelock:3600s:<spec>"    -> TimelockSeconds(3600, <spec>)
//	"allof:<spec>|<spec>|..."  -> AllOf(...)  (no nested allof)
func Parse(spec string, owner address) (Policy, error) {
	spec = strings.TrimSpace(spec)
	switch {
	case spec == "" || spec == "owner":
		return OwnerOnly(owner), nil
	case strings.HasPrefix(spec, "nofm:"):
		parts := strings.SplitN(spec[len("nofm:"):], ":", 2)
		if len(parts) != 2 {
			return nil, perr("nofm:N:addr,addr,...")
		}
		n, err := strconv.Atoi(parts[0])
		if err != nil {
			return nil, perr("nofm: bad N")
		}
		rs, err := parseAddrs(parts[1])
		if err != nil {
			return nil, err
		}
		if n < 1 || n > len(newSet(rs)) {
			return nil, perr("nofm: need 1 <= N <= distinct reviewers")
		}
		return NOfM(rs, n), nil
	case strings.HasPrefix(spec, "unanimous:"):
		rs, err := parseAddrs(spec[len("unanimous:"):])
		if err != nil {
			return nil, err
		}
		return Unanimous(rs), nil
	case strings.HasPrefix(spec, "timelock:"):
		parts := strings.SplitN(spec[len("timelock:"):], ":", 2)
		if len(parts) != 2 {
			return nil, perr("timelock:BLOCKS:<spec> or timelock:SECONDSs:<spec>")
		}
		num, secs := parts[0], false
		if strings.HasSuffix(num, "s") {
			num, secs = num[:len(num)-1], true
		}
		b, err := strconv.ParseInt(num, 10, 64)
		if err != nil || b < 0 {
			return nil, perr("timelock: bad wait")
		}
		inner, err := Parse(parts[1], owner)
		if err != nil {
			return nil, err
		}
		if secs {
			return TimelockSeconds(b, inner), nil
		}
		return Timelock(b, inner), nil
	case strings.HasPrefix(spec, "allof:"):
		var ps []Policy
		for _, s := range strings.Split(spec[len("allof:"):], "|") {
			if strings.HasPrefix(strings.TrimSpace(s), "allof:") {
				return nil, perr("allof: nesting not supported")
			}
			p, err := Parse(s, owner)
			if err != nil {
				return nil, err
			}
			ps = append(ps, p)
		}
		return AllOf(ps...), nil
	}
	return nil, perr("unknown policy " + spec)
}

func parseAddrs(s string) ([]address, error) {
	var rs []address
	for _, part := range strings.Split(s, ",") {
		a := address(strings.TrimSpace(part))
		if !a.IsValid() {
			return nil, perr("bad address " + part)
		}
		rs = append(rs, a)
	}
	return rs, nil
}

type parseError struct{ msg string }

func (e parseError) Error() string { return "policy: " + e.msg }

func perr(m string) error { return parseError{m} }

// ---- introspection (for UIs)

// Check is one rule of a policy evaluated on a merge request.
type Check struct {
	Rule   string // what the rule requires, e.g. "2 of 3 reviewers approve"
	OK     bool
	Detail string // current state, e.g. "1 of 2 required approvals", "until block 130 (5 more blocks)"
}

// Explain evaluates every rule of p on v, in order, without stopping at
// the first failure (CanMerge does). Timelocks report the block (or unix
// time) at which they open; AllOf and Timelock are flattened.
func Explain(p Policy, v MRView) []Check {
	switch q := p.(type) {
	case ownerOnly:
		ok, why := q.CanMerge(v)
		if ok {
			why = "the owner presses Merge"
		}
		return []Check{{Rule: "only the owner " + q.owner.String() + " merges", OK: ok, Detail: why}}
	case nOfM:
		ok, why := q.CanMerge(v)
		return []Check{{Rule: strconv.Itoa(q.n) + " of " + strconv.Itoa(len(q.reviewers)) + " reviewers approve, none rejects",
			OK: ok, Detail: why}}
	case unanimous:
		ok, why := q.CanMerge(v)
		return []Check{{Rule: "all " + strconv.Itoa(len(q.reviewers)) + " reviewers approve", OK: ok, Detail: why}}
	case timelock:
		var c Check
		if q.seconds {
			at := v.OpenedTime + q.wait
			c = Check{Rule: "wait " + strconv.FormatInt(q.wait, 10) + " seconds after the last change", OK: v.NowTime >= at}
			if c.OK {
				c.Detail = "opened at unix time " + strconv.FormatInt(at, 10)
			} else {
				c.Detail = "until unix time " + strconv.FormatInt(at, 10) + " (" + strconv.FormatInt(at-v.NowTime, 10) + " more seconds)"
			}
		} else {
			at := v.OpenedAt + q.wait
			c = Check{Rule: "wait " + strconv.FormatInt(q.wait, 10) + " blocks after the last change", OK: v.Now >= at}
			if c.OK {
				c.Detail = "opened at block " + strconv.FormatInt(at, 10)
			} else {
				c.Detail = "until block " + strconv.FormatInt(at, 10) + " (" + strconv.FormatInt(at-v.Now, 10) + " more blocks)"
			}
		}
		return append([]Check{c}, Explain(q.inner, v)...)
	case allOf:
		var out []Check
		for _, s := range q.ps {
			out = append(out, Explain(s, v)...)
		}
		return out
	}
	ok, why := p.CanMerge(v)
	return []Check{{Rule: p.String(), OK: ok, Detail: why}}
}

// Reviewers lists the addresses whose reviews count under p, in policy
// order without duplicates (nil for a policy type it does not know).
func Reviewers(p Policy) []address {
	var out reviewerSet
	add := func(as []address) {
		for _, a := range as {
			if !out.has(a) {
				out = append(out, a)
			}
		}
	}
	switch q := p.(type) {
	case ownerOnly:
		add([]address{q.owner})
	case nOfM:
		add(q.reviewers)
	case unanimous:
		add(q.reviewers)
	case timelock:
		add(Reviewers(q.inner))
	case allOf:
		for _, s := range q.ps {
			add(Reviewers(s))
		}
	}
	return []address(out)
}
