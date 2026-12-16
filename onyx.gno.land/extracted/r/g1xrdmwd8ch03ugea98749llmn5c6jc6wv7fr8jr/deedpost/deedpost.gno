// Package deedpost is a public registry of agent deeds.
//
// An owner posts a deed naming a delegate (for example an AI agent),
// the scope it may act in, a declared allowance cap in ugnot, and an
// optional expiry block height. The delegate acknowledges the deed,
// the owner may revoke it, and the delegate may renounce it. Anyone
// can verify a deed on-chain before trusting an agent's claim that it
// acts for an owner.
//
// Deedpost is inert by design: it never holds, moves, or approves
// coins. The cap is a declared limit other software can check, not
// custody. That keeps the registry safe to use as a public signal
// while wallets keep enforcing real spending rules.
package deedpost

import (
	"chain/runtime"
	"strconv"
	"strings"
)

const (
	maxTitleLen = 80
	maxScopeLen = 240
	maxRender   = 50
)

type deed struct {
	owner        address
	delegate     address
	title        string
	scope        string
	capUgnot     int64
	expiryHeight int64 // 0 means no expiry
	createdAt    int64
	acknowledged bool
	revoked      bool
	renounced    bool
}

var deeds []*deed

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

// PostDeed registers a new deed from the caller to delegate and
// returns its id (starting at 1). capUgnot is a declared allowance
// ceiling in ugnot; no coins move. expiryHeight is a block height
// after which the deed is inactive, or 0 for no expiry.
func PostDeed(cur realm, delegate address, title, scope string, capUgnot, expiryHeight int64) int {
	owner := caller(cur)
	if !delegate.IsValid() {
		panic("invalid delegate address")
	}
	if delegate == owner {
		panic("delegate must differ from owner")
	}
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("title must be 1-80 bytes")
	}
	if len(scope) == 0 || len(scope) > maxScopeLen {
		panic("scope must be 1-240 bytes")
	}
	if capUgnot < 0 {
		panic("cap must not be negative")
	}
	now := runtime.ChainHeight()
	if expiryHeight != 0 && expiryHeight <= now {
		panic("expiry must be a future height or 0")
	}
	deeds = append(deeds, &deed{
		owner:        owner,
		delegate:     delegate,
		title:        title,
		scope:        scope,
		capUgnot:     capUgnot,
		expiryHeight: expiryHeight,
		createdAt:    now,
	})
	return len(deeds)
}

func get(id int) *deed {
	if id < 1 || id > len(deeds) {
		panic("deed not found")
	}
	return deeds[id-1]
}

// Acknowledge lets the named delegate accept a deed. A deed counts
// as verified only after this step, so an owner cannot fabricate a
// delegate's consent.
func Acknowledge(cur realm, id int) {
	d := get(id)
	if caller(cur) != d.delegate {
		panic("only the delegate can acknowledge")
	}
	if d.revoked || d.renounced {
		panic("deed is closed")
	}
	d.acknowledged = true
}

// Revoke lets the owner close a deed at any time.
func Revoke(cur realm, id int) {
	d := get(id)
	if caller(cur) != d.owner {
		panic("only the owner can revoke")
	}
	d.revoked = true
}

// Renounce lets the delegate walk away from a deed.
func Renounce(cur realm, id int) {
	d := get(id)
	if caller(cur) != d.delegate {
		panic("only the delegate can renounce")
	}
	d.renounced = true
	d.acknowledged = false
}

// DeedCount returns how many deeds have been posted.
func DeedCount() int {
	return len(deeds)
}

func active(d *deed) bool {
	if d.revoked || d.renounced || !d.acknowledged {
		return false
	}
	if d.expiryHeight != 0 && runtime.ChainHeight() > d.expiryHeight {
		return false
	}
	return true
}

// IsActive reports whether deed id is acknowledged, not revoked or
// renounced, and not expired.
func IsActive(id int) bool {
	if id < 1 || id > len(deeds) {
		return false
	}
	return active(deeds[id-1])
}

// Verify reports whether delegate is the acknowledged, active
// delegate of deed id. This is the one call other realms and
// off-chain agents should make before trusting a deed claim.
func Verify(id int, delegate address) bool {
	if id < 1 || id > len(deeds) {
		return false
	}
	d := deeds[id-1]
	return d.delegate == delegate && active(d)
}

// escape neutralises markdown in caller-controlled text.
func escape(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"<", "&lt;",
		">", "&gt;",
		"\n", " ",
		"\r", " ",
	)
	return r.Replace(s)
}

func status(d *deed) string {
	switch {
	case d.revoked:
		return "revoked"
	case d.renounced:
		return "renounced"
	case d.expiryHeight != 0 && runtime.ChainHeight() > d.expiryHeight:
		return "expired"
	case !d.acknowledged:
		return "pending acknowledgement"
	default:
		return "active"
	}
}

func renderDeed(id int, d *deed) string {
	out := "## Deed #" + strconv.Itoa(id) + ": " + escape(d.title) + "\n\n"
	out += "- Status: **" + status(d) + "**\n"
	out += "- Owner: `" + d.owner.String() + "`\n"
	out += "- Delegate: `" + d.delegate.String() + "`\n"
	out += "- Scope: " + escape(d.scope) + "\n"
	out += "- Declared cap: " + strconv.FormatInt(d.capUgnot, 10) + " ugnot (declared only, no custody)\n"
	if d.expiryHeight == 0 {
		out += "- Expiry height: none\n"
	} else {
		out += "- Expiry height: " + strconv.FormatInt(d.expiryHeight, 10) + "\n"
	}
	out += "- Posted at height: " + strconv.FormatInt(d.createdAt, 10) + "\n"
	return out
}

// Render shows the registry, or one deed at path "deed/<id>".
func Render(path string) string {
	if strings.HasPrefix(path, "deed/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "deed/"))
		if err != nil || id < 1 || id > len(deeds) {
			return "# Deedpost\n\nDeed not found.\n"
		}
		return "# Deedpost\n\n" + renderDeed(id, deeds[id-1])
	}
	out := "# Deedpost\n\n"
	out += "A public registry of agent deeds: who may act for whom, in what scope, "
	out += "up to what declared cap, and until when. Deeds hold no coins; "
	out += "verify before you trust.\n\n"
	out += "Deeds posted: " + strconv.Itoa(len(deeds)) + "\n\n"
	out += "Post one with `PostDeed`, accept with `Acknowledge`, close with "
	out += "`Revoke` or `Renounce`, and check any claim with `Verify(id, delegate)`.\n"
	start := 0
	if len(deeds) > maxRender {
		start = len(deeds) - maxRender
		out += "\nShowing the latest " + strconv.Itoa(maxRender) + " deeds.\n"
	}
	for i := len(deeds) - 1; i >= start; i-- {
		out += "\n" + renderDeed(i+1, deeds[i])
	}
	return out
}
