package tinker

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/seqid/v0"
	"gno.land/r/sys/users"
)

const (
	maxPkgPathLen     = 256
	pendingExpiryDays = 7
)

// PostVerifiedLog posts today's log with a deploy attached. The client reads
// the deploy's height and line counts from the chain; the realm checks what it
// can (namespace, recency, order, no double claims) and the squad checks the
// rest by reading the real diff before confirming.
func PostVerifiedLog(cur realm, text, pkgPath, prevPath string,
	deployHeight int64, added, removed int, pending bool,
) seqid.ID {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	// Check the ship before writing anything.
	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 {
		panic(ErrNotInSquad)
	}
	pkgPath, prevPath = mustValidShip(caller, b, pkgPath, prevPath, deployHeight, added, removed)

	l := newLog(caller, text)
	sh := newShip(caller, l, pkgPath, prevPath, deployHeight, added, removed, pending)
	chain.Emit("LogPosted",
		"log", l.ID.String(),
		"author", caller.String(),
		"squad", l.SquadID.String(),
		"verified", "true",
		"ship", sh.ID.String(),
	)
	return l.ID
}

// AttachShip upgrades today's normal log to a verified log, for a deploy that
// landed after the log was posted.
func AttachShip(cur realm, logID seqid.ID, pkgPath, prevPath string,
	deployHeight int64, added, removed int, pending bool,
) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	l := mustGetLog(logID)
	if l.Author != caller {
		panic(ErrNotAuthor)
	}
	if l.Day != today() {
		panic(ErrNotToday)
	}
	if l.ShipID != 0 {
		panic(ErrHasShip)
	}
	b, _ := getBuilder(caller)
	pkgPath, prevPath = mustValidShip(caller, b, pkgPath, prevPath, deployHeight, added, removed)

	sh := newShip(caller, l, pkgPath, prevPath, deployHeight, added, removed, pending)
	chain.Emit("ShipAttached", "log", l.ID.String(), "ship", sh.ID.String(), "author", caller.String())
}

// MarkLive flips a pending ship to live once its deploy left the approval
// queue. Author only. Pending ships older than 7 days can't go live.
func MarkLive(cur realm, shipID seqid.ID) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	sh, ok := getShip(shipID)
	if !ok {
		panic(ErrShipNotFound)
	}
	if sh.Builder != caller {
		panic(ErrNotAuthor)
	}
	if !sh.Pending {
		panic(ErrNotPending)
	}
	l := mustGetLog(sh.LogID)
	if today() > l.Day+pendingExpiryDays {
		panic(ErrPendingExpired)
	}
	sh.Pending = false
	chain.Emit("ShipLive", "ship", sh.ID.String(), "builder", caller.String())

	// Confirms gathered before the ship went live are not possible (Confirm
	// refuses pending ships), so there is nothing to settle here.
}

func newShip(caller address, l *Log, pkgPath, prevPath string,
	deployHeight int64, added, removed int, pending bool,
) *Ship {
	id := shipIDs.Next()
	sh := &Ship{
		ID:           id,
		Builder:      caller,
		LogID:        l.ID,
		PkgPath:      pkgPath,
		PrevPath:     prevPath,
		DeployHeight: deployHeight,
		Added:        added,
		Removed:      removed,
		Pending:      pending,
	}
	ships.Set(idKey(id), sh)
	shipByPath.Set(pkgPath, id)
	userShips.Set(caller.String()+":"+idKey(id), id)
	l.ShipID = id
	return sh
}

// mustValidShip checks everything the realm can check about a claimed deploy
// and returns the cleaned paths.
func mustValidShip(caller address, b *Builder, pkgPath, prevPath string,
	deployHeight int64, added, removed int,
) (string, string) {
	pkgPath = strings.TrimSpace(pkgPath)
	prevPath = strings.TrimSpace(prevPath)
	if !validPkgPath(pkgPath) {
		panic(ErrBadPkgPath)
	}
	if !inNamespace(caller, pkgPath) {
		panic(ErrNotYourNamespace)
	}
	if prevPath != "" {
		if !validPkgPath(prevPath) || prevPath == pkgPath {
			panic(ErrBadPkgPath)
		}
		if !inNamespace(caller, prevPath) {
			panic(ErrNotYourNamespace)
		}
	}
	if shipByPath.Has(pkgPath) {
		panic(ErrShipExists)
	}
	h := runtime.ChainHeight()
	if deployHeight > h {
		panic(ErrFutureHeight)
	}
	if deployHeight < 1 || deployHeight < h-RecencyWindow {
		panic(ErrTooOld)
	}
	if b != nil && deployHeight <= b.LastShipH {
		panic(ErrNotAfterLastShip)
	}
	if added < 0 || removed < 0 || added > MaxLinesChanged || removed > MaxLinesChanged {
		panic(ErrBadLineCount)
	}
	return pkgPath, prevPath
}

// inNamespace reports whether pkgPath sits under the caller's address
// namespace or the caller's registered name in r/sys/users. Only that
// address can deploy there.
func inNamespace(caller address, pkgPath string) bool {
	prefixes := []string{caller.String()}
	if u := users.ResolveAddress(caller); u != nil {
		prefixes = append(prefixes, u.Name())
	}
	for _, ns := range prefixes {
		if strings.HasPrefix(pkgPath, "gno.land/r/"+ns+"/") || strings.HasPrefix(pkgPath, "gno.land/p/"+ns+"/") {
			return true
		}
	}
	return false
}

func validPkgPath(p string) bool {
	if len(p) == 0 || len(p) > maxPkgPathLen {
		return false
	}
	for _, r := range p {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == '/' || r == '.' || r == '_' || r == '-'
		if !ok {
			return false
		}
	}
	return !strings.Contains(p, "..") && !strings.HasSuffix(p, "/")
}
