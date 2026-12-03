// Package handlebar links Gno addresses to external accounts such as
// "alice@github", so any realm can show a human handle next to an address
// and resolve a handle back to the address behind it.
//
// A link needs consent from both sides:
//
//  1. The address owner calls Claim("alice@github"). This proves control of
//     the address and records an open claim.
//  2. The account owner proves control of the external account to an
//     attester for that provider. For GitHub the attester is a public GitHub
//     Action: the account opens an issue titled "link <address>" and GitHub
//     itself authenticates the issue author.
//  3. The attester calls Attest with a public proof URL. The realm only
//     accepts it if a matching, unexpired claim exists, so an attester can
//     never bind an address that did not ask for it.
//
// Every link stores the provider's stable numeric account id, so a renamed
// or recycled account name cannot inherit an old link silently.
package handlebar

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z/handle"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

// ClaimTTL is how many blocks an open claim stays valid (about 7 days on
// onyx-1 at ~3.6 s per block).
const ClaimTTL int64 = 168_000

// MaxProofLen bounds the proof URL stored with a link.
const MaxProofLen = 200

// Link is a verified binding between an address and an external account.
type Link struct {
	Handle   handle.Handle
	Addr     address
	ExtID    string  // provider's stable account id, e.g. GitHub user id
	Proof    string  // public URL where the proof can be re-checked
	Attester address // who verified it
	Height   int64   // block height of the attestation
}

// PendingClaim is an address asking to be linked to a handle.
type PendingClaim struct {
	Handle handle.Handle
	Addr   address
	Height int64
}

// Activity is one entry of the public activity feed.
type Activity struct {
	Kind   string // claimed, linked, unlinked, revoked
	Handle string
	Addr   address
	Height int64
}

const maxActivity = 30

var (
	admin = ownable.NewWithAddress("g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z")

	links     = avl.NewTree() // handle key -> *Link
	byAddr    = avl.NewTree() // address -> *avl.Tree (provider -> *Link)
	claims    = avl.NewTree() // handle key + "|" + address -> *Claim
	attesters = avl.NewTree() // provider + "|" + address -> true

	activity   []Activity
	totalLinks int // links ever created, including later removed ones
)

// ---- user actions ----

// Claim records that the caller wants to be linked to id ("name@provider").
// Finish the link by proving the external account to the provider's attester
// within ClaimTTL blocks.
func Claim(cur realm, id string) string {
	caller := cur.Previous().Address()
	h := mustParse(id)
	ckey := claimKey(h, caller)
	if l := getLink(h); l != nil && l.Addr == caller {
		panic("already linked to this address")
	}
	claims.Set(ckey, &PendingClaim{Handle: h, Addr: caller, Height: runtime.ChainHeight()})
	record("claimed", h, caller)
	chain.Emit("Claimed", "handle", h.String(), "addr", caller.String())
	return "claim open for " + h.String() + ": " + nextStep(h, caller)
}

// CancelClaim removes the caller's open claim on id.
func CancelClaim(cur realm, id string) {
	caller := cur.Previous().Address()
	h := mustParse(id)
	if _, ok := claims.Remove(claimKey(h, caller)); !ok {
		panic("no open claim")
	}
	chain.Emit("ClaimCancelled", "handle", h.String(), "addr", caller.String())
}

// Unlink removes the caller's link to id.
func Unlink(cur realm, id string) {
	caller := cur.Previous().Address()
	h := mustParse(id)
	l := getLink(h)
	if l == nil || l.Addr != caller {
		panic("not linked to caller")
	}
	removeLink(l)
	record("unlinked", h, caller)
	chain.Emit("Unlinked", "handle", h.String(), "addr", caller.String())
}

// ---- attester actions ----

// Attest confirms that the external account behind id is controlled by the
// same person as addr. Only an attester for the provider can call it, and
// only for an open, unexpired claim by addr. extID is the provider's stable
// account id; proof is a public URL anyone can re-check.
//
// If the handle was linked to another address, that link is replaced: the
// newest proof of control wins. If addr was linked to another handle of the
// same provider, that link is replaced too (one handle per provider).
func Attest(cur realm, id string, addr address, extID string, proof string) {
	caller := cur.Previous().Address()
	h := mustParse(id)
	assertAttester(h.Provider, caller)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if extID == "" || len(extID) > 32 {
		panic("invalid external id")
	}
	if len(proof) > MaxProofLen || !strings.HasPrefix(proof, "https://") {
		panic("proof must be an https URL")
	}

	ckey := claimKey(h, addr)
	raw := claims.Get(ckey)
	if raw == nil {
		panic("no open claim for this address and handle")
	}
	c := raw.(*PendingClaim)
	now := runtime.ChainHeight()
	if now-c.Height > ClaimTTL {
		claims.Remove(ckey)
		panic("claim expired")
	}
	claims.Remove(ckey)

	if old := getLink(h); old != nil {
		removeLink(old)
	}
	if old := linkOf(addr, h.Provider); old != nil {
		removeLink(old)
	}

	l := &Link{Handle: h, Addr: addr, ExtID: extID, Proof: proof, Attester: caller, Height: now}
	links.Set(h.Key(), l)
	addrTree(addr, true).Set(h.Provider, l)
	totalLinks++
	record("linked", h, addr)
	chain.Emit("Linked", "handle", h.String(), "addr", addr.String(), "ext_id", extID, "proof", proof)
}

// Revoke removes a link, for example when the external account was deleted
// or renamed. Callable by an attester of the provider or by the admin.
func Revoke(cur realm, id string, reason string) {
	caller := cur.Previous().Address()
	h := mustParse(id)
	if !isAttester(h.Provider, caller) && !admin.OwnedBy(caller) {
		panic("unauthorized")
	}
	l := getLink(h)
	if l == nil {
		panic("not linked")
	}
	removeLink(l)
	record("revoked", h, l.Addr)
	chain.Emit("Revoked", "handle", h.String(), "addr", l.Addr.String(), "reason", reason)
}

// ---- admin actions ----

// AddAttester lets addr attest handles of provider.
func AddAttester(cur realm, provider string, addr address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if !handle.IsProvider(provider) {
		panic("unknown provider")
	}
	if !addr.IsValid() {
		panic("invalid address")
	}
	attesters.Set(provider+"|"+addr.String(), true)
	chain.Emit("AttesterAdded", "provider", provider, "addr", addr.String())
}

// RemoveAttester revokes addr's right to attest handles of provider.
func RemoveAttester(cur realm, provider string, addr address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if _, ok := attesters.Remove(provider + "|" + addr.String()); !ok {
		panic("not an attester")
	}
	chain.Emit("AttesterRemoved", "provider", provider, "addr", addr.String())
}

// TransferAdmin hands the admin role to a new address.
func TransferAdmin(cur realm, newAdmin address) {
	if err := admin.TransferOwnership(0, cur, newAdmin); err != nil {
		panic(err.Error())
	}
}

// ---- read API for other realms and clients ----

// Resolve returns the address linked to id, or "" if none.
func Resolve(id string) address {
	h, err := handle.Parse(id)
	if err != nil {
		return ""
	}
	if l := getLink(h); l != nil {
		return l.Addr
	}
	return ""
}

// HandleOf returns the canonical handle of addr for provider, or "".
func HandleOf(addr address, provider string) string {
	if l := linkOf(addr, provider); l != nil {
		return l.Handle.String()
	}
	return ""
}

// HandlesOf returns every handle linked to addr, ordered by provider.
func HandlesOf(addr address) []string {
	t := addrTree(addr, false)
	if t == nil {
		return nil
	}
	out := []string{}
	t.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Link).Handle.String())
		return false
	})
	return out
}

// Display returns the best human label for addr: its first linked handle,
// or the address itself. Handy for realms that list addresses.
func Display(addr address) string {
	hs := HandlesOf(addr)
	if len(hs) > 0 {
		return hs[0]
	}
	return addr.String()
}

// GetLink returns a copy of the link for id.
func GetLink(id string) (Link, bool) {
	h, err := handle.Parse(id)
	if err != nil {
		return Link{}, false
	}
	l := getLink(h)
	if l == nil {
		return Link{}, false
	}
	return *l, true
}

// HasOpenClaim reports whether addr has an unexpired claim on id. Attesters
// call it before submitting a transaction.
func HasOpenClaim(id string, addr address) bool {
	h, err := handle.Parse(id)
	if err != nil {
		return false
	}
	raw := claims.Get(claimKey(h, addr))
	if raw == nil {
		return false
	}
	return runtime.ChainHeight()-raw.(*PendingClaim).Height <= ClaimTTL
}

// IsAttester reports whether addr may attest handles of provider.
func IsAttester(provider string, addr address) bool {
	return isAttester(provider, addr)
}

// Admin returns the current admin address.
func Admin() address { return admin.Owner() }

// LinkCount returns the number of live links.
func LinkCount() int { return links.Size() }

// ---- internals ----

func mustParse(id string) handle.Handle {
	h, err := handle.Parse(id)
	if err != nil {
		panic(err.Error())
	}
	return h
}

func claimKey(h handle.Handle, addr address) string {
	return h.Key() + "|" + addr.String()
}

func getLink(h handle.Handle) *Link {
	raw := links.Get(h.Key())
	if raw == nil {
		return nil
	}
	return raw.(*Link)
}

func addrTree(addr address, create bool) *avl.Tree {
	raw := byAddr.Get(addr.String())
	if raw != nil {
		return raw.(*avl.Tree)
	}
	if !create {
		return nil
	}
	t := avl.NewTree()
	byAddr.Set(addr.String(), t)
	return t
}

func linkOf(addr address, provider string) *Link {
	t := addrTree(addr, false)
	if t == nil {
		return nil
	}
	raw := t.Get(provider)
	if raw == nil {
		return nil
	}
	return raw.(*Link)
}

func removeLink(l *Link) {
	links.Remove(l.Handle.Key())
	if t := addrTree(l.Addr, false); t != nil {
		t.Remove(l.Handle.Provider)
		if t.Size() == 0 {
			byAddr.Remove(l.Addr.String())
		}
	}
}

func isAttester(provider string, addr address) bool {
	return attesters.Has(provider + "|" + addr.String())
}

func assertAttester(provider string, addr address) {
	if !isAttester(provider, addr) {
		panic("caller is not an attester for " + provider)
	}
}

func record(kind string, h handle.Handle, addr address) {
	activity = append(activity, Activity{Kind: kind, Handle: h.String(), Addr: addr, Height: runtime.ChainHeight()})
	if len(activity) > maxActivity {
		activity = activity[len(activity)-maxActivity:]
	}
}

func nextStep(h handle.Handle, addr address) string {
	switch h.Provider {
	case handle.GitHub:
		return "open an issue titled \"link " + addr.String() + "\" at " + GitHubVerifyRepo + " from the GitHub account " + h.Name
	}
	return "no attester runs for " + h.Provider + " yet"
}
