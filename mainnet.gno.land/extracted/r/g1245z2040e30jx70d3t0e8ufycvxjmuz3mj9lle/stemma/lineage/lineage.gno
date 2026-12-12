// Package lineage is Stemma's on-chain record of which realms were derived
// from which, and what each derivative changed.
//
// Two kinds of record:
//
//   - A declaration is made by the derived realm itself, usually from its
//     init(). The VM tells this realm who is calling, so a declaration can
//     only ever be made by the realm it describes.
//   - An observation is made by a reader (any account) who fetched both
//     packages' public source, fingerprinted them with
//     gno.land/p/g1245z2040e30jx70d3t0e8ufycvxjmuz3mj9lle/stemma/fingerprint and diffed them. Source on gno.land is
//     immutable, so every honest reader gets the same fingerprints; readers
//     who disagree mark the edge as disputed, and anyone can recompute.
package lineage

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1245z2040e30jx70d3t0e8ufycvxjmuz3mj9lle/stemma/fingerprint"
)

const (
	maxParentsPerChild = 3
	maxReadersPerEdge  = 20
	maxNotable         = 5
	maxNotableLen      = 120
	maxNoteLen         = 140
	maxRecent          = 25
)

// Declaration is a derived realm's own statement about its parent.
type Declaration struct {
	Note   string
	Height int64
}

// Observation is one reader's recomputable account of an edge.
type Observation struct {
	Reader       address
	ChildFP      string
	ParentFP     string
	SimilarityBP int // 0..10000, share of parent lines kept in the child
	Added        int
	Removed      int
	Notable      []string
	Height       int64
}

// Edge links a child realm to the package it derives from.
type Edge struct {
	Child    string
	Parent   string
	Declared *Declaration
	readers  avl.Tree // reader address string -> *Observation
}

var (
	edges      avl.Tree // child + "\n" + parent -> *Edge
	parentsOf  avl.Tree // child -> *avl.Tree(parent -> true)
	childrenOf avl.Tree // parent -> *avl.Tree(child -> true)
	fpClaims   avl.Tree // path -> *avl.Tree(fingerprint -> *avl.Tree(reader -> true))
	byFP       avl.Tree // fingerprint -> *avl.Tree(path -> true)
	recent     []string // edge keys, newest last
	nDeclared  int
	nObserved  int
)

// Declare records that the calling realm derives from parent. It must be
// called by a deployed realm (typically from init), never by an account
// or a maketx run script, so the child path comes from the VM, not from
// an argument.
func Declare(cur realm, parent, note string) {
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("only a deployed realm can declare its own parent")
	}
	child := caller.PkgPath()
	if !strings.HasPrefix(child, "gno.land/r/") {
		panic("only realms can declare a parent")
	}
	checkPath(parent)
	if parent == child {
		panic("a realm cannot derive from itself")
	}
	if len(note) > maxNoteLen {
		panic("note too long")
	}
	e := getOrCreateEdge(child, parent)
	if e.Declared == nil {
		nDeclared++
	}
	e.Declared = &Declaration{Note: clean(note), Height: runtime.ChainHeight()}
	touch(child, parent)
	chain.Emit("StemmaDeclare", "child", child, "parent", parent)
}

// Observe records the caller's reading of the edge child -> parent.
// notable is a "|"-separated list of short change descriptions produced
// by the Stemma CLI (for example a swapped address or a changed constant).
// A reader's later observation of the same edge replaces the earlier one.
func Observe(cur realm, child, parent, childFP, parentFP string, similarityBP, added, removed int, notable string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("observations are signed by an account")
	}
	checkPath(child)
	checkPath(parent)
	if child == parent {
		panic("child and parent must differ")
	}
	if !fingerprint.Valid(childFP) || !fingerprint.Valid(parentFP) {
		panic("invalid fingerprint")
	}
	if similarityBP < 0 || similarityBP > 10000 || added < 0 || removed < 0 {
		panic("invalid diff numbers")
	}
	items := []string{}
	if notable != "" {
		for _, s := range strings.Split(notable, "|") {
			s = clean(s)
			if s == "" {
				continue
			}
			if len(s) > maxNotableLen {
				s = s[:maxNotableLen]
			}
			items = append(items, s)
			if len(items) == maxNotable {
				break
			}
		}
	}

	e := getOrCreateEdge(child, parent)
	reader := caller.Address().String()
	prev, had := lookup(&e.readers, reader)
	if !had && e.readers.Size() >= maxReadersPerEdge {
		panic("this edge already has the maximum number of readers")
	}
	if had {
		old := prev.(*Observation)
		unclaim(child, old.ChildFP, reader)
		unclaim(parent, old.ParentFP, reader)
	} else {
		nObserved++
	}
	e.readers.Set(reader, &Observation{
		Reader:       caller.Address(),
		ChildFP:      childFP,
		ParentFP:     parentFP,
		SimilarityBP: similarityBP,
		Added:        added,
		Removed:      removed,
		Notable:      items,
		Height:       runtime.ChainHeight(),
	})
	claim(child, childFP, reader)
	claim(parent, parentFP, reader)
	touch(child, parent)
	chain.Emit("StemmaObserve", "child", child, "parent", parent, "reader", reader, "childFP", childFP)
}

// --- read API for other realms and clients ---

// Parents returns the paths child is recorded as deriving from.
func Parents(child string) []string { return keys(&parentsOf, child) }

// Children returns the realms recorded as deriving from parent.
func Children(parent string) []string { return keys(&childrenOf, parent) }

// IsDeclared reports whether child itself declared parent.
func IsDeclared(child, parent string) bool {
	e := getEdge(child, parent)
	return e != nil && e.Declared != nil
}

// Status summarises an edge: "none", "declared", "observed", "copy" or
// "disputed", plus the number of readers.
func Status(child, parent string) (string, int) {
	e := getEdge(child, parent)
	if e == nil {
		return "none", 0
	}
	n := e.readers.Size()
	if n == 0 {
		return "declared", 0
	}
	cfp, pfp, agree := consensus(e)
	if !agree {
		return "disputed", n
	}
	if cfp == pfp {
		return "copy", n
	}
	return "observed", n
}

// FingerprintOf returns the fingerprint readers agree on for path, or ""
// with disputed=true when readers disagree.
func FingerprintOf(path string) (fp string, readers int, disputed bool) {
	v, ok := lookup(&fpClaims, path)
	if !ok {
		return "", 0, false
	}
	t := v.(*avl.Tree)
	if t.Size() > 1 {
		return "", 0, true
	}
	t.Iterate("", "", func(k string, v any) bool {
		fp = k
		readers = v.(*avl.Tree).Size()
		return true
	})
	return fp, readers, false
}

// SameSource returns every path readers fingerprinted as fp.
func SameSource(fp string) []string {
	v, ok := lookup(&byFP, fp)
	if !ok {
		return nil
	}
	out := []string{}
	v.(*avl.Tree).Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// --- internals ---

// lookup adapts avl.Tree.Get, which returns nil for a missing key.
// Every value stored here is non-nil.
func lookup(t *avl.Tree, key string) (any, bool) {
	v := t.Get(key)
	return v, v != nil
}

func edgeKey(child, parent string) string { return child + "\n" + parent }

func getEdge(child, parent string) *Edge {
	v, ok := lookup(&edges, edgeKey(child, parent))
	if !ok {
		return nil
	}
	return v.(*Edge)
}

func getOrCreateEdge(child, parent string) *Edge {
	if e := getEdge(child, parent); e != nil {
		return e
	}
	if len(keys(&parentsOf, child)) >= maxParentsPerChild {
		panic("a realm can have at most 3 recorded parents")
	}
	e := &Edge{Child: child, Parent: parent}
	edges.Set(edgeKey(child, parent), e)
	addToSet(&parentsOf, child, parent)
	addToSet(&childrenOf, parent, child)
	return e
}

func consensus(e *Edge) (cfp, pfp string, agree bool) {
	agree = true
	first := true
	e.readers.Iterate("", "", func(_ string, v any) bool {
		o := v.(*Observation)
		if first {
			cfp, pfp, first = o.ChildFP, o.ParentFP, false
			return false
		}
		if o.ChildFP != cfp || o.ParentFP != pfp {
			agree = false
			return true
		}
		return false
	})
	return
}

func claim(path, fp, reader string) {
	fps := subtree(&fpClaims, path)
	readers := subtree(fps, fp)
	readers.Set(reader, true)
	addToSet(&byFP, fp, path)
}

func unclaim(path, fp, reader string) {
	v, ok := lookup(&fpClaims, path)
	if !ok {
		return
	}
	fps := v.(*avl.Tree)
	r, ok := lookup(fps, fp)
	if !ok {
		return
	}
	readers := r.(*avl.Tree)
	readers.Remove(reader)
	if readers.Size() == 0 {
		fps.Remove(fp)
		if s, ok := lookup(&byFP, fp); ok {
			s.(*avl.Tree).Remove(path)
			if s.(*avl.Tree).Size() == 0 {
				byFP.Remove(fp)
			}
		}
	}
	if fps.Size() == 0 {
		fpClaims.Remove(path)
	}
}

func touch(child, parent string) {
	k := edgeKey(child, parent)
	for i, r := range recent {
		if r == k {
			recent = append(recent[:i], recent[i+1:]...)
			break
		}
	}
	recent = append(recent, k)
	if len(recent) > maxRecent {
		recent = recent[len(recent)-maxRecent:]
	}
}

func subtree(t *avl.Tree, key string) *avl.Tree {
	if v, ok := lookup(t, key); ok {
		return v.(*avl.Tree)
	}
	s := avl.NewTree()
	t.Set(key, s)
	return s
}

func addToSet(t *avl.Tree, key, member string) { subtree(t, key).Set(member, true) }

func keys(t *avl.Tree, key string) []string {
	v, ok := lookup(t, key)
	if !ok {
		return nil
	}
	out := []string{}
	v.(*avl.Tree).Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// checkPath accepts package paths on this chain: gno.land/r/... or
// gno.land/p/..., lowercase letters, digits, "_", "-", "." and "/".
// The strict alphabet is also what keeps rendered pages free of markup
// injection, since paths are printed as they are.
func checkPath(p string) {
	if len(p) < 13 || len(p) > 200 {
		panic("invalid package path: " + p)
	}
	if !strings.HasPrefix(p, "gno.land/r/") && !strings.HasPrefix(p, "gno.land/p/") {
		panic("invalid package path: " + p)
	}
	if strings.HasSuffix(p, "/") || strings.Contains(p, "//") || strings.Contains(p, "..") {
		panic("invalid package path: " + p)
	}
	for _, c := range p {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == '/'
		if !ok {
			panic("invalid package path: " + p)
		}
	}
}

// clean keeps printable ASCII and drops backticks, angle brackets and the
// table separator. Render prints free text only inside code spans, where
// markdown is not interpreted, so these are the only characters that could
// break out of one.
func clean(s string) string {
	var b strings.Builder
	for _, c := range s {
		if c < 32 || c > 126 {
			continue
		}
		switch c {
		case '`', '<', '>', '|':
			continue
		}
		b.WriteRune(c)
	}
	return strings.TrimSpace(b.String())
}
