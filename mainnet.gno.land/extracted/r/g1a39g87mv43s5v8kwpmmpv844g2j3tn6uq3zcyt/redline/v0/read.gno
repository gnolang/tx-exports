package redline

import (
	"strconv"
	"strings"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/chunk"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"
)

// Read API: non-crossing, returns plain values only (strings, ints,
// bools, addresses), never pointers into realm state. Commit ids are
// 64-char hex strings.

// Head returns the head commit id of a branch, or "" if it has none.
func Head(repo, branch string) string {
	b := mustRepo(repo).mustBranch(branch)
	if b.Head == "" {
		return ""
	}
	return hexID(b.Head)
}

// Read returns the content of path at ref (branch, commit id or prefix).
// It concatenates chunk texts; no line splitting.
func Read(repo, ref, path string) string {
	r := mustRepo(repo)
	es, ok := r.entries(r.resolve(ref), path)
	if !ok {
		panic("redline: no file " + strconv.Quote(path) + " at " + ref)
	}
	return r.textOf(es)
}

// Files lists the paths present at ref.
func Files(repo, ref string) []string {
	c := mustRepo(repo).resolve(ref)
	out := make([]string, len(c.Files))
	for i, f := range c.Files {
		out[i] = f.Path
	}
	return out
}

// Log returns up to n commits reachable from ref along first parents,
// newest first, one per line: "<seq> <id> <author> <msg>".
func Log(repo, ref string, n int) string {
	var sb strings.Builder
	r := mustRepo(repo)
	c := r.resolve(ref)
	for i := 0; i < n; i++ {
		sb.WriteString(strconv.Itoa(c.Seq) + " " + hexID(c.ID) + " " + c.Author.String() + " " + c.Msg + "\n")
		if len(c.Parents) == 0 {
			break
		}
		c = r.loadCommit(c.Parents[0])
	}
	return sb.String()
}

// Diff returns a unified diff of path between refs a and b (3 lines of
// context). A path missing on one side diffs against the empty file.
func Diff(repo, a, b, path string) string {
	r := mustRepo(repo)
	ea, _ := r.entries(r.resolve(a), path)
	eb, _ := r.entries(r.resolve(b), path)
	hs, _, _ := r.diffEntries(ea, eb)
	return diff.Unified(hs)
}

// diffEntries diffs two versions chunk-wise: leading and trailing chunks
// they share are skipped (keeping >= 3 lines of context on each side),
// Myers runs on the rest, and hunk line numbers are shifted back.
func (r *Repo) diffEntries(ea, eb []chunk.Entry) (hunks []diff.Hunk, ins, del int) {
	pre, suf := chunk.CommonEnds(ea, eb)
	ctx := 0
	for pre > 0 && ctx < 3 {
		pre--
		ctx += ea[pre].Lines
	}
	ctx = 0
	for suf > 0 && ctx < 3 {
		suf--
		ctx += ea[len(ea)-1-suf].Lines
	}
	la := chunk.Texts(r.linesOf(ea[pre : len(ea)-suf]))
	lb := chunk.Texts(r.linesOf(eb[pre : len(eb)-suf]))
	edits := diff.Myers(la, lb)
	ins, del = diff.Stats(edits)
	off := chunk.CountLines(ea[:pre])
	return diff.Offset(diff.Hunks(edits, 3), off, off), ins, del
}

// Blame returns one line per file line: "<seq>\t<commit id>\t<text>".
func Blame(repo, ref, path string) string {
	r := mustRepo(repo)
	es, ok := r.entries(r.resolve(ref), path)
	if !ok {
		panic("redline: no file " + strconv.Quote(path) + " at " + ref)
	}
	var sb strings.Builder
	for _, l := range r.linesOf(es) {
		sb.WriteString(strconv.Itoa(int(l.Origin)) + "\t" + hexID(r.idAtSeq(int(l.Origin))) + "\t" + l.Text + "\n")
	}
	return sb.String()
}

// SignedCommit returns the commit id `who` last signed in repo ("" if none).
func SignedCommit(repo string, who address) string {
	s, ok := mustRepo(repo).signature(who)
	if !ok {
		return ""
	}
	return hexID(s.Commit)
}

// HasSignedHead reports whether `who` signed the current head of branch.
// Fails safe: unknown repo, branch or empty branch return false.
func HasSignedHead(repo, branch string, who address) bool {
	r, ok := repos[repo]
	if !ok {
		return false
	}
	b, ok := r.branch(branch)
	if !ok || b.Head == "" {
		return false
	}
	s, ok := r.signature(who)
	return ok && s.Commit == b.Head
}

// Stats returns repo-level numbers: commits, branches, stored chunks and
// chunk record bytes.
func Stats(repo string) (commits, branches, chunks, bytes int) {
	r := mustRepo(repo)
	return r.seq, len(r.refs), r.nChunks, r.chunkBytes
}

// CommitInfo returns the numbers recorded for a commit: sequence number,
// lines inserted/deleted vs first parent, chunks added, chunks shared and
// chunk record bytes added.
func CommitInfo(repo, ref string) (seq, ins, del, newChunks, shared, newBytes int) {
	c := mustRepo(repo).resolve(ref)
	return c.Seq, c.Ins, c.Del, c.NewChunks, c.Shared, c.NewBytes
}

// Signatures lists every signature in repo, sorted by signer, one per
// line: "<signer>\t<commit id>\t<height>\t<pkgpath>" (pkgpath is "" for a
// user). Each signer has one signature: signing again replaces it.
func Signatures(repo string) string {
	r := mustRepo(repo)
	var sb strings.Builder
	for _, k := range sortedKeys(r.sigs) {
		s, _ := r.signature(address(k))
		sb.WriteString(k + "\t" + hexID(s.Commit) + "\t" + strconv.FormatInt(s.Height, 10) + "\t" + s.PkgPath + "\n")
	}
	return sb.String()
}

// Version returns the 1-based position of commit `ref` on the first-parent
// history of `branch` (1 = the branch's root commit), or 0 if the commit
// is not on it. The charter "v7" labels come from here.
func Version(repo, branch, ref string) int {
	r := mustRepo(repo)
	b := r.mustBranch(branch)
	if b.Head == "" {
		return 0
	}
	want := r.resolve(ref).ID
	c := r.loadCommit(b.Head)
	depth, at := 1, -1
	for {
		if c.ID == want {
			at = depth
		}
		if len(c.Parents) == 0 {
			break
		}
		c = r.loadCommit(c.Parents[0])
		depth++
	}
	if at < 0 {
		return 0
	}
	return depth - at + 1
}

// MainProtected reports whether ProtectMain has been called on repo.
func MainProtected(repo string) bool { return mustRepo(repo).Protected }
