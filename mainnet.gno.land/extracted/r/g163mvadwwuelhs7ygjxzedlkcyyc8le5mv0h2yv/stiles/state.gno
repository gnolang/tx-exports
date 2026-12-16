package stiles

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	MinDelayFloor = 10        // blocks
	MaxMinDelay   = 1_000_000 // blocks
	MaxSuite      = 10
	MaxClassLen   = 32
)

// Storage layout. Measured on gno.land: one avl insert stores about 2-3 KB,
// one string appended to a slice about 90 bytes. So the only tree maps realm
// paths to realms; each realm keeps its records, runs and findings as compact
// string lines, and two global lists locate run and finding IDs.
//
// Every list is chunked (see lines): appending rewrites one chunk of at most
// chunkSize lines plus a header array 1/32 the size of the list, never the
// whole history, so the cost of a write grows only slowly with earlier runs.
var (
	realms  avl.Tree // path -> *Realm
	runLoc  lines    // line n-1 = "path|index" for run-<n>
	findLoc lines    // line n-1 = "path|index" for fnd-<n>
)

const chunkSize = 32

// lines is an append-only list of strings stored in fixed-size chunks.
type lines struct {
	chunks [][]string
	n      int
}

func (l *lines) add(s string) int {
	if len(l.chunks) == 0 || len(l.chunks[len(l.chunks)-1]) == chunkSize {
		l.chunks = append(l.chunks, nil)
	}
	last := len(l.chunks) - 1
	l.chunks[last] = append(l.chunks[last], s)
	l.n++
	return l.n - 1
}

func (l *lines) at(i int) string { return l.chunks[i/chunkSize][i%chunkSize] }

func (l *lines) size() int { return l.n }

func getRealm(path string) (*Realm, bool) {
	v := realms.Get(path)
	if v == nil {
		return nil, false
	}
	return v.(*Realm), true
}

func mustRealm(path string) *Realm {
	r, ok := getRealm(path)
	if !ok {
		fail(ErrUnknownRealm, path)
	}
	return r
}

// mustAdmin checks that the transaction comes straight from r's admin
// (a user call, not another realm acting on the admin's behalf).
func mustAdmin(cur realm, r *Realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != r.Admin {
		fail(ErrNotAdmin, "")
	}
	r.AdminActed = true
}

// locate resolves "run-<n>" / "fnd-<n>" through a location list. n is
// strictly decimal: no sign and no leading zero, so each ID has one spelling.
func locate(loc *lines, prefix, id string) (*Realm, int, bool) {
	if !strings.HasPrefix(id, prefix) {
		return nil, 0, false
	}
	num := id[len(prefix):]
	if num == "" || len(num) > 9 || num[0] == '0' || strings.Trim(num, "0123456789") != "" {
		return nil, 0, false
	}
	n, err := strconv.Atoi(num)
	if err != nil || n < 1 || n > loc.size() {
		return nil, 0, false
	}
	l := loc.at(n - 1)
	bar := strings.LastIndex(l, "|")
	idx, _ := strconv.Atoi(l[bar+1:])
	r, ok := getRealm(l[:bar])
	return r, idx, ok
}
