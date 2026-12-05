// Package belfry is the on-chain half of Belfry: the record of who watches which
// realm page. A watch names a render path (a realm, optionally with a sub-path)
// and optionally one heading of that page. The Belfry relay reads these watches,
// diffs the pages when transactions touch them, and notifies the watcher.
//
// Watched realms do not need to know about Belfry; any page gnoweb can render
// can be watched.
package belfry

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// MaxWatchesPerAddress bounds what one address can ask the relay to do.
	MaxWatchesPerAddress = 25
	maxPathLen           = 200
	maxSectionLen        = 80
)

// Sub is one subscription to one render path.
type Sub struct {
	ID      seqid.ID
	Owner   address
	Path    string // e.g. "gno.land/r/gov/dao" or "gno.land/r/gov/dao:20"
	Section string // optional heading text; empty means the whole page
	Height  int64  // block height when the watch was created
}

var (
	nextID  seqid.ID
	watches = avl.NewTree() // id.Binary() -> *Sub
	byOwner = avl.NewTree() // owner -> *avl.Tree (id.Binary() -> *Sub)
	byPath  = avl.NewTree() // path -> int (number of watches)
	links   = avl.NewTree() // owner -> hex sha256 of the one-time Telegram link code
)

// Watch subscribes the caller to a render path, optionally scoped to one
// section heading. It returns the new watch id.
func Watch(cur realm, path, section string) int {
	owner := cur.Previous().Address()
	path = strings.TrimSpace(path)
	section = strings.TrimSpace(section)
	if err := validatePath(path); err != "" {
		panic(err)
	}
	if err := validateSection(section); err != "" {
		panic(err)
	}
	mine := ownerTree(owner, true)
	if mine.Size() >= MaxWatchesPerAddress {
		panic("watch limit reached: " + strconv.Itoa(MaxWatchesPerAddress) + " per address")
	}
	dup := false
	mine.Iterate("", "", func(_ string, v any) bool {
		w := v.(*Sub)
		if w.Path == path && w.Section == section {
			dup = true
			return true
		}
		return false
	})
	if dup {
		panic("already watching this page")
	}

	w := &Sub{ID: nextID.Next(), Owner: owner, Path: path, Section: section, Height: runtime.ChainHeight()}
	watches.Set(w.ID.Binary(), w)
	mine.Set(w.ID.Binary(), w)
	byPath.Set(path, pathCount(path)+1)
	return int(w.ID)
}

// Unwatch removes one of the caller's watches. Only the owner can remove it.
func Unwatch(cur realm, id int) {
	owner := cur.Previous().Address()
	if id <= 0 {
		panic("unknown watch")
	}
	key := seqid.ID(id).Binary()
	v := watches.Get(key)
	if v == nil {
		panic("unknown watch")
	}
	w := v.(*Sub)
	if w.Owner != owner {
		panic("not your watch")
	}
	watches.Remove(key)
	ownerTree(owner, false).Remove(key)
	if n := pathCount(w.Path) - 1; n > 0 {
		byPath.Set(w.Path, n)
	} else {
		byPath.Remove(w.Path)
	}
}

// Link records the sha256 (hex) of a one-time code the caller will send to the
// Belfry Telegram bot. The bot binds a chat to this address only if the code it
// receives hashes to the value stored here, so nobody can attach their chat to
// someone else's watches. Calling Link again replaces the previous code.
func Link(cur realm, codeHash string) {
	owner := cur.Previous().Address()
	codeHash = strings.ToLower(strings.TrimSpace(codeHash))
	if b, err := hex.DecodeString(codeHash); err != nil || len(b) != sha256.Size {
		panic("codeHash must be a hex sha256")
	}
	links.Set(owner.String(), codeHash)
}

// LinkedHash returns the stored code hash for an address, or "".
func LinkedHash(addr address) string {
	if v := links.Get(addr.String()); v != nil {
		return v.(string)
	}
	return ""
}

// WatchesAfter lists up to limit watches with an id greater than afterID, one
// per line: id, owner, height, path, section, separated by tabs. Paths and
// sections cannot contain tabs or newlines, so the format is unambiguous.
func WatchesAfter(afterID, limit int) string {
	if limit <= 0 || limit > 200 {
		limit = 200
	}
	if afterID < 0 {
		afterID = 0
	}
	var b strings.Builder
	n := 0
	watches.Iterate(seqid.ID(afterID+1).Binary(), "", func(_ string, v any) bool {
		w := v.(*Sub)
		b.WriteString(strconv.Itoa(int(w.ID)) + "\t" + w.Owner.String() + "\t" + strconv.FormatInt(w.Height, 10) + "\t" + w.Path + "\t" + w.Section + "\n")
		n++
		return n >= limit
	})
	return b.String()
}

// WatchExists reports whether a watch id is still active (the relay uses it to
// drop watches that were removed).
func WatchExists(id int) bool {
	return id > 0 && watches.Has(seqid.ID(id).Binary())
}

// Count returns the number of active watches.
func Count() int { return watches.Size() }

func ownerTree(owner address, create bool) *avl.Tree {
	if v := byOwner.Get(owner.String()); v != nil {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	if create {
		byOwner.Set(owner.String(), t)
	}
	return t
}

func pathCount(path string) int {
	if v := byPath.Get(path); v != nil {
		return v.(int)
	}
	return 0
}

func validatePath(path string) string {
	if !strings.HasPrefix(path, "gno.land/r/") {
		return "path must start with gno.land/r/"
	}
	if len(path) > maxPathLen {
		return "path is longer than " + strconv.Itoa(maxPathLen) + " characters"
	}
	realmPart := path
	if i := strings.Index(path, ":"); i >= 0 {
		realmPart = path[:i]
	}
	if len(realmPart) <= len("gno.land/r/") || strings.HasSuffix(realmPart, "/") {
		return "path must name a realm"
	}
	for _, r := range path {
		if r <= ' ' || r == 0x7f || r == '"' || r == '\\' {
			return "path contains a character that is not allowed"
		}
	}
	return ""
}

func validateSection(section string) string {
	if len(section) > maxSectionLen {
		return "section is longer than " + strconv.Itoa(maxSectionLen) + " characters"
	}
	for _, r := range section {
		if r < ' ' || r == 0x7f {
			return "section contains a control character"
		}
	}
	return ""
}
