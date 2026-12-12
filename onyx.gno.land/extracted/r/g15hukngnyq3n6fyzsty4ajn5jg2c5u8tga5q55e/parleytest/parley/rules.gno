package parley

import (
	"chain"
	"strings"
)

// A rule is registered under the path of the realm that registers it, so a
// rule's name is also where its code can be read. A path is registered once
// and cannot be replaced.

func ruleCaller(cur realm) string {
	caller := cur.Previous()
	path := caller.PkgPath()
	if caller.IsUser() || path == "" || strings.Contains(path, "#") || !strings.Contains(path, "/r/") {
		panic("only a realm can register a rule")
	}
	return path
}

// RegisterOfferRule registers the calling realm's offer rule.
func RegisterOfferRule(cur realm, fn OfferRule) {
	enter()
	refuseCoins()
	path := ruleCaller(cur)
	if fn == nil {
		panic("rule is nil")
	}
	if offerRules.Has(path) {
		panic("this realm already registered an offer rule")
	}
	offerRules.Set(path, fn)
	chain.Emit("OfferRuleRegistered", "rule", path)
}

// RegisterPrivacyRule registers the calling realm's privacy rule: the check
// run when a request is posted, the check run when an offer is handed over,
// and the check run at closing.
func RegisterPrivacyRule(cur realm, post PostCheck, handOver HandOverCheck, closing CloseCheck) {
	enter()
	refuseCoins()
	path := ruleCaller(cur)
	if post == nil || handOver == nil || closing == nil {
		panic("rule is nil")
	}
	if privacyRules.Has(path) {
		panic("this realm already registered a privacy rule")
	}
	privacyRules.Set(path, &privacyRule{post: post, handOver: handOver, closing: closing})
	chain.Emit("PrivacyRuleRegistered", "rule", path)
}

// HasOfferRule and HasPrivacyRule report whether a rule is registered.
func HasOfferRule(path string) bool   { return offerRules.Has(path) }
func HasPrivacyRule(path string) bool { return privacyRules.Has(path) }

// The ask functions run code from other realms. The busy flag is set for
// the whole time that code runs. If a rule panics the transaction is aborted
// and nothing here is kept, so the flag cannot get stuck.

// askOfferRules runs every offer rule of the request.
func askOfferRules(r *request, filler address) bool {
	q := OfferQuery{RequestID: r.id, Owner: r.owner, Filler: filler}
	busy = true
	ok := true
	for _, path := range r.offerRules {
		fn := offerRules.Get(path).(OfferRule)
		if !fn(q) {
			ok = false
			break
		}
	}
	busy = false
	return ok
}

func askPost(rule string, q PostQuery) bool {
	pr := privacyRules.Get(rule).(*privacyRule)
	busy = true
	ok := pr.post(q)
	busy = false
	return ok
}

func askHandOver(r *request, q HandOverQuery) bool {
	pr := privacyRules.Get(r.privacyRule).(*privacyRule)
	busy = true
	ok := pr.handOver(q)
	busy = false
	return ok
}

func askClose(r *request, q CloseQuery) bool {
	pr := privacyRules.Get(r.privacyRule).(*privacyRule)
	busy = true
	ok := pr.closing(q)
	busy = false
	return ok
}

// splitRules turns "a,b" into its parts, refusing blanks and repeats.
func splitRules(list string) []string {
	if list == "" {
		return nil
	}
	parts := strings.Split(list, ",")
	if len(parts) > MaxOfferRules {
		panic("too many offer rules")
	}
	for i, p := range parts {
		if p == "" {
			panic("empty offer rule")
		}
		for j := 0; j < i; j++ {
			if parts[j] == p {
				panic("offer rule listed twice")
			}
		}
	}
	return parts
}
