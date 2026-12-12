package stiles

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
)

// ProposeRules appends rule version N+1, active from height + MinDelay.
// Only the admin, in a direct call; one pending version at a time.
func ProposeRules(cur realm, path, rulesText string) int {
	r := mustRealm(path)
	mustAdmin(cur, r)
	if _, ok := pendingVersion(r); ok {
		fail(ErrPendingExists, "")
	}
	rs, err := rules.Parse(rulesText)
	if err != nil {
		fail(ErrRulesParse, err.Error())
	}
	active := r.Versions[activeVersion(r)-1].RuleSet
	diff := rules.Diff(active, rs)
	if len(diff) == 0 {
		fail(ErrNoChange, "")
	}
	h := runtime.ChainHeight()
	v := len(r.Versions) + 1
	rs.Version = v
	r.Versions = append(r.Versions, RuleVersion{
		RuleSet:    rs,
		ProposedAt: h,
		ActivateAt: h + r.MinDelay,
		Proposer:   r.Admin,
	})
	appendRecord(r, KindRulesProposed, "v"+strconv.Itoa(v)+": "+strings.Join(diff, ", "), v)
	chain.Emit("RulesProposed", "path", path, "version", strconv.Itoa(v),
		"activateAt", strconv.FormatInt(h+r.MinDelay, 10))
	return v
}

// CancelRules cancels the pending version before it activates. It stays in history.
func CancelRules(cur realm, path string) {
	r := mustRealm(path)
	mustAdmin(cur, r)
	v, ok := pendingVersion(r)
	if !ok {
		fail(ErrNoPending, "")
	}
	r.Versions[v-1].Cancelled = true
	appendRecord(r, KindRulesCancelled, "v"+strconv.Itoa(v), v)
	chain.Emit("RulesCancelled", "path", path, "version", strconv.Itoa(v))
}

// activeVersion is the highest uncancelled version whose ActivateAt has been reached.
func activeVersion(r *Realm) int { return versionAt(r, runtime.ChainHeight()) }

// pendingVersion is the uncancelled version still waiting for its height.
func pendingVersion(r *Realm) (int, bool) {
	h := runtime.ChainHeight()
	last := r.Versions[len(r.Versions)-1]
	if !last.Cancelled && last.ActivateAt > h {
		return len(r.Versions), true
	}
	return 0, false
}

// lookupVersion returns a copy of a rule version, for rules.Replay.
func lookupVersion(r *Realm) func(int) (rules.RuleSet, bool) {
	return func(v int) (rules.RuleSet, bool) {
		if v < 1 || v > len(r.Versions) || r.Versions[v-1].Cancelled {
			return rules.RuleSet{}, false
		}
		return r.Versions[v-1].RuleSet.Copy(), true
	}
}
