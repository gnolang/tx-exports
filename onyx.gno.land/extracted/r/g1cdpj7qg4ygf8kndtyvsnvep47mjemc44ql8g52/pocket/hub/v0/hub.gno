// Package hub keeps a curated registry of claimable sources and renders,
// for any address, what it holds and what it can collect across Gno apps.
//
// Apps (or adapters written for them) register a claimable.Source from
// their own realm. The owner approves a source after reviewing its code;
// only approved sources are called when a page renders. The hub never holds
// or moves funds: every "Collect" link opens a transaction on the app's own
// realm.
package hub

import (
	"chain"

	claimable "gno.land/p/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/claimable/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const (
	RegisterEvent   = "SourceRegistered"
	UnregisterEvent = "SourceUnregistered"
	ApproveEvent    = "SourceApproved"
	RevokeEvent     = "SourceRevoked"

	// MaxItemsPerSource bounds how many items one source can put on a page.
	MaxItemsPerSource = 50
)

type entry struct {
	pkgPath  string
	src      claimable.Source
	approved bool
}

var (
	owner   = ownable.NewWithAddress(InitialOwner)
	sources = avl.NewTree() // realm pkgPath -> *entry
)

func init() {
	if !InitialOwner.IsValid() {
		panic("hub: InitialOwner is not a valid address")
	}
}

// Register records src for the calling realm. Only realms can register, and
// a realm can only register itself: the key is the caller's package path,
// never anything the caller supplies. Re-registering replaces the source and
// sends it back to review.
func Register(cur realm, src claimable.Source) {
	if !cur.IsCurrent() {
		panic("hub: spoofed realm")
	}
	prev := cur.Previous()
	if prev.IsUser() {
		panic("hub: only a realm can register a source")
	}
	if src == nil {
		panic("hub: nil source")
	}
	path := prev.PkgPath()
	sources.Set(path, &entry{pkgPath: path, src: src})
	chain.Emit(RegisterEvent, "pkgpath", path)
}

// Unregister removes the calling realm's source.
func Unregister(cur realm) {
	if !cur.IsCurrent() {
		panic("hub: spoofed realm")
	}
	path := cur.Previous().PkgPath()
	if _, removed := sources.Remove(path); !removed {
		panic("hub: source not registered")
	}
	chain.Emit(UnregisterEvent, "pkgpath", path)
}

// Approve makes a registered source visible on account pages. Owner only.
func Approve(cur realm, pkgPath string) {
	if !cur.IsCurrent() {
		panic("hub: spoofed realm")
	}
	owner.AssertOwnedBy(cur.Previous().Address())
	mustEntry(pkgPath).approved = true
	chain.Emit(ApproveEvent, "pkgpath", pkgPath)
}

// Revoke hides a source without removing it. Owner only.
func Revoke(cur realm, pkgPath string) {
	if !cur.IsCurrent() {
		panic("hub: spoofed realm")
	}
	owner.AssertOwnedBy(cur.Previous().Address())
	mustEntry(pkgPath).approved = false
	chain.Emit(RevokeEvent, "pkgpath", pkgPath)
}

// TransferOwnership hands curation to newOwner, for example a DAO realm.
func TransferOwnership(cur realm, newOwner address) {
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err)
	}
}

// Owner returns the current curator address.
func Owner() address { return owner.Owner() }

// IsRegistered reports whether pkgPath has a source on file.
func IsRegistered(pkgPath string) bool { return sources.Has(pkgPath) }

// IsApproved reports whether pkgPath's source is shown on account pages.
func IsApproved(pkgPath string) bool {
	e := getEntry(pkgPath)
	return e != nil && e.approved
}

func getEntry(pkgPath string) *entry {
	v := sources.Get(pkgPath)
	if v == nil {
		return nil
	}
	return v.(*entry)
}

func mustEntry(pkgPath string) *entry {
	e := getEntry(pkgPath)
	if e == nil {
		panic("hub: source not registered: " + pkgPath)
	}
	return e
}

// pendingFrom calls one source defensively: a panicking source is reported
// as failed instead of breaking the whole page, invalid items are dropped,
// and the item count is capped.
func pendingFrom(e *entry, owner address, hints []string) (items []claimable.Item, failed bool) {
	defer func() {
		if r := recover(); r != nil {
			items = nil
			failed = true
		}
	}()
	raw := e.src.Pending(owner, hints)
	for _, it := range raw {
		if it.Amount == 0 || it.Validate() != nil {
			continue
		}
		items = append(items, it)
		if len(items) == MaxItemsPerSource {
			break
		}
	}
	return items, false
}
