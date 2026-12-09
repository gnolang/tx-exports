// Package proxy is a QA fixture: a realm that tries to spend a user's
// attached coins through the Noren hub on their behalf. The hub must refuse.
package proxy

import hub "gno.land/r/nym-noren001/hub/v2"

// TipThrough forwards to hub.Tip, hoping the hub reads the user's OriginSend.
func TipThrough(cur realm, page address) {
	hub.Tip(cross(cur), page, "via a proxy realm")
}

// PledgeThrough does the same for a goal pledge.
func PledgeThrough(cur realm, page address) {
	hub.Pledge(cross(cur), page, "via a proxy realm")
}

func Render(string) string { return "Noren QA fixture: a proxy realm the hub must refuse." }
