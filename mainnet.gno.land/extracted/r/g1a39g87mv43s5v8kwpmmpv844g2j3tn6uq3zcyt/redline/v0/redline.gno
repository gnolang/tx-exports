// Package redline is an on-chain document repository: commit, branch,
// diff, blame and sign exact versions of a text (a DAO charter, terms of
// service, a license), with the version graph and content stored in the
// realm and diffs computed by the contract itself.
//
// Storage model (measured in SPIKES.md, spike 5 and "Phase 2 optimization"):
//   - a file version is a manifest: 35 bytes per content-defined chunk
//     (sha256 id, byte length, line count);
//   - chunks (~8 lines) and commits are packed strings in one keyed store
//     per repo (16 map buckets), shared by every version that uses them;
//   - every line carries the sequence number of the commit that introduced
//     it (run-length encoded in the chunk record), which is what blame reads;
//   - a commit stores the manifest only for the file it changed.
package redline

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/chunk"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/policy"
)

// Limits keep every transaction well inside the 3B gas block limit.
// MaxLineBytes * chunk.MaxLines must stay <= chunk.MaxChunkBytes.
const (
	MaxFileBytes = 64 * 1024
	MaxFileLines = 1000
	MaxLineBytes = 2000
	MaxMsgBytes  = 200
	MaxPathBytes = 96
	MainBranch   = "main"
)

// Repo is one document repository. ID = Namespace + "/" + Name, where
// Namespace is the creator's address, or its package path when a realm
// creates the repo, so two creators can each have a "charter".
type Repo struct {
	ID         string
	Namespace  string
	Name       string
	Owner      address
	PolicySpec string
	Policy     policy.Policy
	CreatedAt  int64
	// Protected is set once by ProtectMain and never cleared: main then
	// advances only through Merge, and the policy is frozen.
	Protected bool

	objs   [NumBuckets]map[string]string // keyed object store, see store.gno
	refs   map[string]string             // branch name -> packed branchRef
	sigs   map[string]string             // signer address -> packed signature
	seqIDs string                        // raw commit ids by seq
	mrs    []*MR                         // merge requests, !N at index N-1

	seq        int
	nChunks    int // chunks stored
	chunkBytes int // bytes of chunk records stored (keys included)
	refsNew    int // chunk references that added a chunk
	refsShared int // chunk references that reused a stored chunk
}

var (
	repos     = map[string]*Repo{} // repo id -> repo
	repoOrder []string             // repo ids in creation order, for the home page
)

// ---------------------------------------------------------------------------
// Write API (crossing functions)

// CreateRepo creates a repository owned by the caller, with an empty
// "main" branch, and returns its id "<namespace>/<name>": the namespace is
// the caller's address for a user, or the caller's package path for a
// realm. policySpec is parsed by policy.Parse ("" = owner only).
func CreateRepo(cur realm, name, policySpec string) string {
	prev := cur.Previous()
	caller := prev.Address()
	ns := prev.PkgPath()
	if ns == "" {
		ns = caller.String()
	}
	if !validName(name, 32, false) {
		panic("redline: repo name must match [a-z0-9][a-z0-9-]{0,31}")
	}
	id := ns + "/" + name
	if _, ok := repos[id]; ok {
		panic("redline: repo " + id + " already exists")
	}
	p, err := policy.Parse(policySpec, caller)
	if err != nil {
		panic("redline: " + err.Error())
	}
	h := runtime.ChainHeight()
	r := &Repo{ID: id, Namespace: ns, Name: name, Owner: caller, PolicySpec: policySpec, Policy: p, CreatedAt: h,
		refs: map[string]string{}, sigs: map[string]string{}}
	r.setBranch(branchRef{Name: MainBranch, Creator: caller, CreatedAt: h})
	repos[id] = r
	repoOrder = append(repoOrder, id)
	chain.Emit("RepoCreated", "repo", id, "owner", caller.String(), "policy", p.String())
	return id
}

// SetPolicy replaces the repo's merge policy (owner only). Open merge
// requests are judged by the policy in force when Merge is called.
// Rejected once main is protected: the policy is frozen with it.
func SetPolicy(cur realm, repo, policySpec string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	if caller != r.Owner {
		panic("redline: only the owner " + r.Owner.String() + " can change the policy of " + repo)
	}
	if r.Protected {
		panic("redline: main of " + repo + " is protected: the merge policy is frozen")
	}
	p, err := policy.Parse(policySpec, r.Owner)
	if err != nil {
		panic("redline: " + err.Error())
	}
	r.Policy, r.PolicySpec = p, policySpec
	chain.Emit("PolicySet", "repo", repo, "policy", p.String())
}

// ProtectMain makes main of repo merge-only (owner only, one way: there
// is no call that undoes it). Afterwards no one, the owner included, can
// Commit or Patch main directly once it has a first commit; main moves
// only by Merge of a merge request under the current policy, and
// SetPolicy is rejected, so the review rule in force now cannot be
// weakened later. Set the final policy first, then protect.
func ProtectMain(cur realm, repo string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	if caller != r.Owner {
		panic("redline: only the owner " + r.Owner.String() + " can protect main of " + repo)
	}
	if r.Protected {
		panic("redline: main of " + repo + " is already protected")
	}
	r.Protected = true
	chain.Emit("MainProtected", "repo", repo, "policy", r.Policy.String())
}

// Commit writes `content` to `path` on `branch`. parentHash must equal the
// branch's current head id ("" for an empty branch): optimistic
// concurrency, so two editors can never silently overwrite each other.
// Returns the new commit id.
func Commit(cur realm, repo, branch, path, content, parentHash, msg string) string {
	prev := cur.Previous()
	r := mustRepo(repo)
	b, head := r.checkWrite(prev.Address(), branch, parentHash)
	content = normalize(content)
	if len(content) > MaxFileBytes {
		panic("redline: file larger than " + strconv.Itoa(MaxFileBytes) + " bytes")
	}
	old, hadFile := r.entries(head, path)
	fc := r.rebuildContent(old, content, uint32(r.seq+1))
	return r.finishCommit(prev.Address(), prev.PkgPath(), b, head, path, old, hadFile, fc, msg)
}

// Patch replaces lines from..to (1-based, inclusive) of `path` with
// `text` (may be empty to delete; use to = from-1 to insert before
// `from`). It is the form-friendly way to edit a long file, and only the
// chunks holding lines from..to are read.
func Patch(cur realm, repo, branch, path string, from, to int, text, parentHash, msg string) string {
	prev := cur.Previous()
	r := mustRepo(repo)
	b, head := r.checkWrite(prev.Address(), branch, parentHash)
	old, hadFile := r.entries(head, path)
	n := chunk.CountLines(old)
	if from < 1 || from > n+1 || to < from-1 || to > n {
		panic("redline: patch range " + strconv.Itoa(from) + ".." + strconv.Itoa(to) +
			" outside 1.." + strconv.Itoa(n))
	}
	// chunks [pk, sk) hold lines from-1 .. to-1 (0-based); an insertion
	// re-chunks the chunk it lands in (the last one when appending)
	pk, sk, first := 0, 0, 0
	if len(old) > 0 {
		at := from - 1
		if at == n {
			at = n - 1
		}
		last := to - 1
		if last < at {
			last = at
		}
		line := 0
		pk = -1
		for i, e := range old {
			if pk < 0 && at < line+e.Lines {
				pk, first = i, line
			}
			if last < line+e.Lines {
				sk = i + 1
				break
			}
			line += e.Lines
		}
	}
	oldMid := r.linesOf(old[pk:sk])
	repl := diff.SplitLines(normalize(text))
	newMid := make([]string, 0, len(oldMid)+len(repl))
	newMid = append(newMid, chunk.Texts(oldMid[:from-1-first])...)
	newMid = append(newMid, repl...)
	newMid = append(newMid, chunk.Texts(oldMid[to-first:])...)
	fc := r.rebuild(old, pk, sk, oldMid, newMid, uint32(r.seq+1))
	return r.finishCommit(prev.Address(), prev.PkgPath(), b, head, path, old, hadFile, fc, msg)
}

// Branch creates branch `name` at `from` (a branch name or commit id).
// Anyone may create a branch; its creator may commit to it directly.
func Branch(cur realm, repo, from, name string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	if !validName(name, 40, true) {
		panic("redline: branch name must match [a-z0-9][a-z0-9/-]{0,39}")
	}
	if _, ok := r.refs[name]; ok {
		panic("redline: branch " + name + " already exists")
	}
	c := r.resolve(from)
	r.setBranch(branchRef{Name: name, Head: c.ID, Creator: caller, CreatedAt: runtime.ChainHeight()})
	chain.Emit("BranchCreated", "repo", repo, "branch", name, "at", hexID(c.ID))
}

// Sign records that the caller (a user or a realm) agrees to an exact
// commit. A later commit on the branch does not carry the signature over.
func Sign(cur realm, repo, ref string) string {
	prev := cur.Previous()
	r := mustRepo(repo)
	c := r.resolve(ref)
	r.setSignature(signature{Signer: prev.Address(), PkgPath: prev.PkgPath(), Commit: c.ID, Height: runtime.ChainHeight()})
	chain.Emit("Signed", "repo", repo, "commit", hexID(c.ID), "signer", prev.Address().String())
	return hexID(c.ID)
}

// ---------------------------------------------------------------------------
// internals

// checkWrite enforces who may commit to branch and the optimistic
// concurrency check. Returns the branch and its head (nil when empty).
func (r *Repo) checkWrite(author address, branch, parentHash string) (branchRef, *commit) {
	b, ok := r.branch(branch)
	if !ok {
		panic("redline: unknown branch " + strconv.Quote(branch))
	}
	if author != r.Owner && author != b.Creator {
		panic("redline: " + author.String() + " may not commit to " + r.ID + " branch " + branch +
			" (create a branch and open a merge request)")
	}
	if r.Protected && branch == MainBranch && b.Head != "" {
		panic("redline: main of " + r.ID + " is protected: it changes only by Merge" +
			" (create a branch and open a merge request)")
	}
	head := ""
	if b.Head != "" {
		head = hexID(b.Head)
	}
	if parentHash != head {
		panic("redline: stale parent: " + branch + " head is " + displayID(head) + ", got " + displayID(parentHash))
	}
	if b.Head == "" {
		return b, nil
	}
	return b, r.loadCommit(b.Head)
}

// fileChange is the outcome of rebuilding one file.
type fileChange struct {
	manifest  string
	lines     int
	bytes     int
	ins, del  int
	newChunks int
	shared    int
	newBytes  int
}

// rebuild produces the new manifest of a file from its old entries, the
// unchanged leading (old[:pk]) and trailing (old[sk:]) chunks, the old
// middle lines (with blame origins) and the new middle lines. Myers runs
// on the middle only; unchanged lines keep their origin, inserted lines
// get `seq`. New chunks are stored.
func (r *Repo) rebuild(old []chunk.Entry, pk, sk int, oldMid []chunk.Line, newMid []string, seq uint32) fileChange {
	for i, l := range newMid {
		if len(l) > MaxLineBytes {
			panic("redline: line " + strconv.Itoa(chunk.CountLines(old[:pk])+i+1) + " longer than " +
				strconv.Itoa(MaxLineBytes) + " bytes")
		}
	}
	edits := diff.Myers(chunk.Texts(oldMid), newMid)
	lines := make([]chunk.Line, 0, len(newMid))
	for _, e := range edits {
		switch e.Op {
		case diff.Equal:
			lines = append(lines, oldMid[e.A])
		case diff.Insert:
			lines = append(lines, chunk.Line{Text: e.Text, Origin: seq})
		}
	}
	var fc fileChange
	fc.ins, fc.del = diff.Stats(edits)
	return r.assemble(old, pk, sk, lines, fc)
}

// rebuildContent turns a whole new file version into a manifest while
// touching as little of the old version as possible:
//
//  1. chunk.MatchEnds hashes slices of content against the old manifest
//     to find unchanged leading/trailing chunks (no line splitting);
//  2. only the middle content[off:end] is split into lines and re-chunked
//     (chunk.Resplit, resynchronising with the old trailing chunks);
//  3. a new chunk whose id is already stored is reused as is, so only the
//     old chunks that disappeared are decoded; Myers between their lines
//     and the lines of the genuinely new chunks carries blame origins over
//     and gives the +/- line counts.
func (r *Repo) rebuildContent(old []chunk.Entry, content string, seq uint32) fileChange {
	pk, off, sk, end := chunk.MatchEnds(content, old)
	mid := diff.SplitLines(content[off:end])
	for i, l := range mid {
		if len(l) > MaxLineBytes {
			panic("redline: line " + strconv.Itoa(chunk.CountLines(old[:pk])+i+1) + " longer than " +
				strconv.Itoa(MaxLineBytes) + " bytes")
		}
	}
	cs, consumed := chunk.Resplit(chunk.FromStrings(mid, 0), old[sk:], r.loadLines)

	// old chunks replaced by this version (by id; duplicates are harmless)
	kept := map[string]bool{}
	var fresh []*chunk.Chunk
	for _, c := range cs {
		if _, ok := r.get(kindChunk + c.ID); ok {
			kept[c.ID] = true
		} else {
			fresh = append(fresh, c)
		}
	}
	var removed []chunk.Line
	for _, e := range old[pk : sk+consumed] {
		if !kept[e.ID] {
			removed = append(removed, r.loadLines(e)...)
		}
	}
	var added []string
	for _, c := range fresh {
		added = append(added, chunk.Texts(c.Lines)...)
	}
	edits := diff.Myers(chunk.Texts(removed), added)
	var fc fileChange
	fc.ins, fc.del = diff.Stats(edits)
	origins := make([]uint32, 0, len(added))
	for _, e := range edits {
		switch e.Op {
		case diff.Equal:
			origins = append(origins, removed[e.A].Origin)
		case diff.Insert:
			origins = append(origins, seq)
		}
	}
	k := 0
	for _, c := range fresh {
		for i := range c.Lines {
			c.Lines[i].Origin = origins[k]
			k++
		}
	}

	es := make([]chunk.Entry, 0, pk+len(cs)+len(old)-sk-consumed)
	es = append(es, old[:pk]...)
	for _, c := range cs {
		if n := r.storeChunk(c); n > 0 {
			fc.newChunks++
			fc.newBytes += n
		} else {
			fc.shared++
		}
		es = append(es, c.Entry())
	}
	es = append(es, old[sk+consumed:]...)
	fc.shared += pk + len(old) - sk - consumed
	return r.finish(es, fc)
}

// assemble re-chunks `lines` between old[:pk] and old[sk:], stores new
// chunks and fills in the manifest and counters of fc.
func (r *Repo) assemble(old []chunk.Entry, pk, sk int, lines []chunk.Line, fc fileChange) fileChange {
	cs, consumed := chunk.Resplit(lines, old[sk:], r.loadLines)
	es := make([]chunk.Entry, 0, pk+len(cs)+len(old)-sk-consumed)
	es = append(es, old[:pk]...)
	for _, c := range cs {
		n := r.storeChunk(c)
		if n == 0 {
			fc.shared++
		} else {
			fc.newChunks++
			fc.newBytes += n
		}
		es = append(es, c.Entry())
	}
	es = append(es, old[sk+consumed:]...)
	fc.shared += pk + len(old) - sk - consumed
	return r.finish(es, fc)
}

// finish fills in the manifest, line and byte counts of fc.
func (r *Repo) finish(es []chunk.Entry, fc fileChange) fileChange {
	for _, e := range es {
		fc.lines += e.Lines
		fc.bytes += e.Bytes + 1
	}
	if fc.lines > MaxFileLines {
		panic("redline: file longer than " + strconv.Itoa(MaxFileLines) + " lines")
	}
	fc.manifest = chunk.EncodeEntries(es)
	return fc
}

func (r *Repo) finishCommit(author address, authorPkg string, b branchRef, head *commit, path string,
	old []chunk.Entry, hadFile bool, fc fileChange, msg string) string {
	if !validPath(path) {
		panic("redline: invalid path " + strconv.Quote(path))
	}
	if len(msg) == 0 || len(msg) > MaxMsgBytes {
		panic("redline: commit message must be 1.." + strconv.Itoa(MaxMsgBytes) + " bytes")
	}
	if hadFile && fc.manifest == chunk.EncodeEntries(old) {
		panic("redline: no changes to " + path)
	}
	c := &commit{Seq: r.seq + 1, Height: runtime.ChainHeight(), Time: time.Now().Unix(),
		Author: author, AuthorPkg: authorPkg, Msg: msg, Path: path,
		Ins: fc.ins, Del: fc.del, NewChunks: fc.newChunks, Shared: fc.shared, NewBytes: fc.newBytes}
	var parentFiles []fileEntry
	if head != nil {
		c.Parents = []string{head.ID}
		c.Gen = head.Gen + 1
		parentFiles = inherit(head)
	} else {
		c.Gen = 1
	}
	nf := fileEntry{Path: path, Lines: fc.lines, Bytes: fc.bytes, Hash: hashOf(fc.manifest), Manifest: fc.manifest}
	c.Files = withFile(parentFiles, nf)
	c.ID = commitID(c)
	r.storeCommit(c)
	r.seq = c.Seq
	r.refsNew += fc.newChunks
	r.refsShared += fc.shared
	b.Head = c.ID
	r.setBranch(b)
	chain.Emit("Commit", "repo", r.ID, "branch", b.Name, "id", hexID(c.ID), "path", path,
		"ins", strconv.Itoa(fc.ins), "del", strconv.Itoa(fc.del), "newBytes", strconv.Itoa(fc.newBytes))
	return hexID(c.ID)
}

func hashOf(s string) string {
	h := sha256.Sum256([]byte(s))
	return string(h[:])
}

// inherit copies a commit's file list for a child commit: manifests that
// live in the parent become references to it.
func inherit(p *commit) []fileEntry {
	out := make([]fileEntry, len(p.Files))
	for i, f := range p.Files {
		if f.Loc == 0 {
			f.Loc = p.Seq
			f.Manifest = ""
		}
		out[i] = f
	}
	return out
}

func withFile(files []fileEntry, nf fileEntry) []fileEntry {
	out := make([]fileEntry, 0, len(files)+1)
	placed := false
	for _, f := range files {
		if !placed && f.Path >= nf.Path {
			out = append(out, nf)
			placed = true
			if f.Path == nf.Path {
				continue
			}
		}
		out = append(out, f)
	}
	if !placed {
		out = append(out, nf)
	}
	return out
}

// resolve turns a branch name, full commit id or unique id prefix (>= 7
// hex chars) into a commit.
func (r *Repo) resolve(ref string) *commit {
	if b, ok := r.branch(ref); ok {
		if b.Head == "" {
			panic("redline: branch " + ref + " has no commits")
		}
		return r.loadCommit(b.Head)
	}
	if len(ref) >= 7 && len(ref) <= 64 && isHex(ref) {
		if len(ref) == 64 {
			raw, _ := hex.DecodeString(ref)
			if rec, ok := r.get(kindCommit + string(raw)); ok {
				return decodeCommit(string(raw), rec)
			}
		} else if id := r.findPrefix(ref); id != "" {
			return r.loadCommit(id)
		}
	}
	panic("redline: unknown ref " + strconv.Quote(ref))
}

// findPrefix scans seqIDs (32 bytes per commit) for a unique id with the
// given hex prefix, comparing raw bytes natively.
func (r *Repo) findPrefix(p string) string {
	even := p[:len(p)/2*2]
	raw, _ := hex.DecodeString(even)
	var odd byte
	hasOdd := len(p)%2 == 1
	if hasOdd {
		v, _ := hex.DecodeString(p[len(p)-1:] + "0")
		odd = v[0]
	}
	found := ""
	for s := 1; s*32 <= len(r.seqIDs); s++ {
		id := r.seqIDs[(s-1)*32 : s*32]
		if id[:len(raw)] != string(raw) {
			continue
		}
		if hasOdd && id[len(raw)]&0xf0 != odd {
			continue
		}
		if found != "" && found != id {
			panic("redline: ambiguous commit prefix " + p)
		}
		found = id
	}
	return found
}

func mustRepo(id string) *Repo {
	r, ok := repos[id]
	if !ok {
		panic("redline: unknown repo " + strconv.Quote(id) + " (ids are <creator>/<name>)")
	}
	return r
}

func (r *Repo) mustBranch(name string) branchRef {
	b, ok := r.branch(name)
	if !ok {
		panic("redline: unknown branch " + strconv.Quote(name))
	}
	return b
}

// normalize unifies line breaks with the native markdown.NormalizeBreaks
// (0.56 gas/byte; two strings.ReplaceAll passes cost ~109M gas on a 12 KB
// file) and ends non-empty content with "\n".
func normalize(s string) string {
	s = markdown.NormalizeBreaks(s)
	if s != "" && s[len(s)-1] != '\n' {
		s += "\n"
	}
	return s
}

func validName(s string, max int, slash bool) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || (i > 0 && (c == '-' || (slash && c == '/')))
		if !ok {
			return false
		}
	}
	return true
}

func validPath(p string) bool {
	if len(p) == 0 || len(p) > MaxPathBytes || p[0] == '/' || p[len(p)-1] == '/' || strings.Contains(p, "..") || strings.Contains(p, "//") {
		return false
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_' || c == '/') {
			return false
		}
	}
	return true
}

func isHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func displayID(id string) string {
	if id == "" {
		return "(none)"
	}
	if len(id) > 12 {
		return id[:12]
	}
	return id
}
