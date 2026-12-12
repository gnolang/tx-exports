package redline

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/chunk"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/merge3"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/pack"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/policy"
)

// Merge requests.
//
// OpenMR finds the merge base (lowest common ancestor by generation
// number) and runs diff3 ONCE per changed file, on the chunks that differ
// between base, ours (dst) and theirs (src) only. The result is cached in
// the MR: per file, where the merged region sits in dst's manifest and the
// region itself as a delta against dst's lines there (kept runs are counts;
// only inserted lines are stored, with their blame origins), so a clean
// one-line merge caches one line, not the region.
// Render only reads this cache. The cache is recomputed only by Refresh
// (after src or dst moved) or replaced for one file by Resolve. Merge turns
// the cached result into chunks and a two-parent commit; it never runs
// diff3.
//
// Approvals are tied to content: new commits on src (seen by Refresh) or a
// Resolve clear all reviews; a move of dst alone keeps them.

const (
	MROpen   = "open"
	MRMerged = "merged"
	MRClosed = "closed"
)

// file status in a merge request
const (
	fsTheirs   = 1 // only src changed the file: take src's manifest as is
	fsMerged   = 2 // both changed it, diff3 merged it cleanly
	fsConflict = 3 // both changed it and diff3 found conflicts
	fsResolved = 4 // content supplied by Resolve
)

var statusNames = []string{"", "take src", "merged", "conflict", "resolved"}

// MR is one merge request. Per-file results and reviews are packed strings.
type MR struct {
	ID          int
	Title       string
	Author      address
	Src, Dst    string // branch names
	State       string
	OpenedAt    int64 // block height
	ChangedAt   int64 // height of the last content change (open, src moved, resolve)
	ChangedTime int64 // unix seconds of the same
	ComputedAt  int64 // height when the cache was last computed

	// cache
	SrcHead, DstHead, Base string // raw commit ids ("" base: no common ancestor)
	Conflicts              int
	Ins, Del               int
	files                  []string          // packed mrFile, sorted by path
	reviews                map[string]string // reviewer -> packed review

	MergedAs string // raw id of the merge commit
	ClosedBy address
}

type mrFile struct {
	Path      string
	Status    int
	DstPK     int    // dst entries [:DstPK] precede the merged region
	DstSK     int    // dst entries [DstSK:] follow it (Resplit may consume some)
	MidStart  int    // 0-based line where the region starts
	Delta     string // merged region as edits against dst lines (see encodeDelta)
	Lines     int    // lines in the merged file (with markers if conflict)
	Ins, Del  int    // vs dst
	Conflicts int
}

func encodeMRFile(f mrFile) string {
	w := pack.NewWriter(len(f.Delta) + len(f.Path) + 32)
	w.String(f.Path)
	w.Byte(byte(f.Status))
	w.Int(f.DstPK)
	w.Int(f.DstSK)
	w.Int(f.MidStart)
	w.Int(f.Lines)
	w.Int(f.Ins)
	w.Int(f.Del)
	w.Int(f.Conflicts)
	w.Raw(f.Delta)
	return w.Done()
}

func decodeMRFile(s string) mrFile {
	rd := pack.NewReader(s)
	f := mrFile{Path: rd.String(), Status: int(rd.Byte())}
	f.DstPK, f.DstSK, f.MidStart, f.Lines = rd.Int(), rd.Int(), rd.Int(), rd.Int()
	f.Ins, f.Del, f.Conflicts = rd.Int(), rd.Int(), rd.Int()
	f.Delta = rd.Rest()
	return f
}

func (m *MR) fileList() []mrFile {
	out := make([]mrFile, len(m.files))
	for i, s := range m.files {
		out[i] = decodeMRFile(s)
	}
	return out
}

func (m *MR) setFiles(fs []mrFile) {
	m.files = make([]string, len(fs))
	m.Conflicts, m.Ins, m.Del = 0, 0, 0
	for i, f := range fs {
		m.files[i] = encodeMRFile(f)
		m.Conflicts += f.Conflicts
		m.Ins += f.Ins
		m.Del += f.Del
	}
}

type review struct {
	Reviewer address
	Approve  bool
	Height   int64
	Note     string
}

func (m *MR) reviewList() []review {
	var out []review
	for _, k := range sortedKeys(m.reviews) {
		rd := pack.NewReader(m.reviews[k])
		out = append(out, review{Reviewer: address(k), Approve: rd.Byte() == 1, Height: int64(rd.Uvarint()), Note: rd.Rest()})
	}
	return out
}

// ---------------------------------------------------------------------------
// Write API

// OpenMR opens merge request !N from branch src into branch dst and
// computes the three-way merge once. Anyone may open one. Returns N.
func OpenMR(cur realm, repo, src, dst, title string) int {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	if len(title) == 0 || len(title) > MaxMsgBytes {
		panic("redline: title must be 1.." + strconv.Itoa(MaxMsgBytes) + " bytes")
	}
	if src == dst {
		panic("redline: source and target branch are the same")
	}
	h := runtime.ChainHeight()
	m := &MR{ID: len(r.mrs) + 1, Title: title, Author: caller, Src: src, Dst: dst, State: MROpen,
		OpenedAt: h, ChangedAt: h, ChangedTime: time.Now().Unix(), reviews: map[string]string{}}
	r.computeMR(m)
	r.mrs = append(r.mrs, m)
	chain.Emit("MROpened", "repo", repo, "mr", strconv.Itoa(m.ID), "src", src, "dst", dst,
		"conflicts", strconv.Itoa(m.Conflicts))
	return m.ID
}

// Review records the caller's verdict on merge request mr: approve, or
// request changes (approve = false). Only reviewers under the repo policy
// may review, not the author, only on an up-to-date MR. Repeating the same
// verdict is rejected; the opposite verdict replaces the earlier one.
func Review(cur realm, repo string, mr int, approve bool, note string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	r.mustBeFresh(m)
	if caller == m.Author {
		panic("redline: authors cannot review their own merge request")
	}
	if !r.Policy.IsReviewer(caller) {
		panic("redline: " + caller.String() + " is not a reviewer under policy " + r.Policy.String())
	}
	if len(note) > MaxMsgBytes {
		panic("redline: note longer than " + strconv.Itoa(MaxMsgBytes) + " bytes")
	}
	if prev, ok := m.reviews[caller.String()]; ok && (prev[0] == 1) == approve {
		if approve {
			panic("redline: " + caller.String() + " already approved !" + strconv.Itoa(mr))
		}
		panic("redline: " + caller.String() + " already requested changes on !" + strconv.Itoa(mr))
	}
	w := pack.NewWriter(16 + len(note))
	if approve {
		w.Byte(1)
	} else {
		w.Byte(0)
	}
	w.Uvarint(uint64(runtime.ChainHeight()))
	w.Raw(note)
	m.reviews[caller.String()] = w.Done()
	verdict := "approve"
	if !approve {
		verdict = "request-changes"
	}
	chain.Emit("MRReviewed", "repo", repo, "mr", strconv.Itoa(mr), "reviewer", caller.String(), "verdict", verdict)
}

// Resolve sets the merged content of `path` in merge request mr (MR author
// or repo owner). The content must not contain conflict markers. Reviews
// are cleared because the proposed result changed.
func Resolve(cur realm, repo string, mr int, path, content string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	if caller != m.Author && caller != r.Owner {
		panic("redline: only the author or the repo owner can resolve !" + strconv.Itoa(mr))
	}
	r.mustBeFresh(m)
	fs, idx := m.mustFile(path)
	r.resolveFile(m, fs, idx, content)
}

// ResolveRegion is Resolve for web forms: `text` replaces only the region
// shown on the merge request page for `path` (lines MidStart+1 .. +n of
// the cached result, conflict markers included), and the rest of the file
// is taken from the target branch. The region of a 1-conflict MR is a few
// lines, so it fits the 10-row gnoweb textarea; a whole-file Resolve
// needs gnokey or the CLI.
func ResolveRegion(cur realm, repo string, mr int, path, text string) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	if caller != m.Author && caller != r.Owner {
		panic("redline: only the author or the repo owner can resolve !" + strconv.Itoa(mr))
	}
	r.mustBeFresh(m)
	fs, idx := m.mustFile(path)
	f := fs[idx]
	if f.Status == fsTheirs {
		panic("redline: " + strconv.Quote(path) + " has no merged region in !" + strconv.Itoa(mr))
	}
	eO, _ := r.entries(r.loadCommit(m.DstHead), path)
	text = normalize(text)
	content := r.textOf(eO[:f.DstPK]) + text + r.textOf(eO[f.DstSK:])
	r.resolveFile(m, fs, idx, content)
}

// mustFile returns the MR's file list and the index of path in it.
func (m *MR) mustFile(path string) ([]mrFile, int) {
	fs := m.fileList()
	for i, f := range fs {
		if f.Path == path {
			return fs, i
		}
	}
	panic("redline: " + strconv.Quote(path) + " is not part of !" + strconv.Itoa(m.ID))
}

// resolveFile replaces the cached result of fs[idx] by content.
func (r *Repo) resolveFile(m *MR, fs []mrFile, idx int, content string) {
	path, repo, mr := fs[idx].Path, r.ID, m.ID
	content = normalize(content)
	if len(content) > MaxFileBytes {
		panic("redline: file larger than " + strconv.Itoa(MaxFileBytes) + " bytes")
	}
	eO, _ := r.entries(r.loadCommit(m.DstHead), path)
	eT, _ := r.entries(r.loadCommit(m.SrcHead), path)
	pk, off, sk, end := chunk.MatchEnds(content, eO)
	mid := diff.SplitLines(content[off:end])
	for i, l := range mid {
		if isMarker(l) {
			panic("redline: line " + strconv.Itoa(chunk.CountLines(eO[:pk])+i+1) + " is a conflict marker")
		}
		if len(l) > MaxLineBytes {
			panic("redline: line longer than " + strconv.Itoa(MaxLineBytes) + " bytes")
		}
	}
	midO := r.linesOf(eO[pk:sk])
	tpk, _, tsk, _ := chunk.MatchEnds(content, eT)
	midT := r.linesOf(eT[tpk:tsk])
	edits := diff.Myers(chunk.Texts(midO), mid)
	ins, del := diff.Stats(edits)
	fs[idx] = mrFile{Path: path, Status: fsResolved, DstPK: pk, DstSK: sk, MidStart: chunk.CountLines(eO[:pk]),
		Delta: encodeDelta(edits, mid, theirsOrigins(mid, midT)),
		Lines: chunk.CountLines(eO[:pk]) + len(mid) + chunk.CountLines(eO[sk:]), Ins: ins, Del: del}
	m.setFiles(fs)
	m.reviews = map[string]string{}
	m.ChangedAt, m.ChangedTime = runtime.ChainHeight(), time.Now().Unix()
	chain.Emit("MRResolved", "repo", repo, "mr", strconv.Itoa(mr), "path", path, "conflicts", strconv.Itoa(m.Conflicts))
}

// Refresh recomputes merge request mr after its source or target branch
// moved (anyone may call it). New source commits clear the reviews; a
// moved target keeps them. Resolutions are recomputed from scratch.
// Returns false when the MR was already up to date.
func Refresh(cur realm, repo string, mr int) bool {
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	src, dst := r.mustBranch(m.Src), r.mustBranch(m.Dst)
	if src.Head == m.SrcHead && dst.Head == m.DstHead {
		return false
	}
	srcMoved := src.Head != m.SrcHead
	r.computeMR(m)
	if srcMoved {
		m.reviews = map[string]string{}
		m.ChangedAt, m.ChangedTime = runtime.ChainHeight(), time.Now().Unix()
	}
	chain.Emit("MRRefreshed", "repo", repo, "mr", strconv.Itoa(mr), "conflicts", strconv.Itoa(m.Conflicts))
	return true
}

// Close closes merge request mr without merging (author or repo owner).
func Close(cur realm, repo string, mr int) {
	caller := cur.Previous().Address()
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	if caller != m.Author && caller != r.Owner {
		panic("redline: only the author or the repo owner can close !" + strconv.Itoa(mr))
	}
	m.State, m.ClosedBy = MRClosed, caller
	chain.Emit("MRClosed", "repo", repo, "mr", strconv.Itoa(mr))
}

// Merge merges an up-to-date, conflict-free merge request if the repo
// policy allows the caller to. It writes a commit with parents (dst head,
// src head) built from the cached merge result and moves dst to it.
// Returns the merge commit id.
func Merge(cur realm, repo string, mr int) string {
	prev := cur.Previous()
	r := mustRepo(repo)
	m := r.mustOpenMR(mr)
	r.mustBeFresh(m)
	if m.Conflicts > 0 {
		panic("redline: !" + strconv.Itoa(mr) + " has " + strconv.Itoa(m.Conflicts) + " unresolved conflicts")
	}
	if ok, why := r.Policy.CanMerge(r.view(m, prev.Address())); !ok {
		panic("redline: cannot merge !" + strconv.Itoa(mr) + " yet: " + why + " (policy " + r.Policy.String() + ")")
	}
	ours, theirs := r.loadCommit(m.DstHead), r.loadCommit(m.SrcHead)
	c := &commit{Seq: r.seq + 1, Height: runtime.ChainHeight(), Time: time.Now().Unix(),
		Author: prev.Address(), AuthorPkg: prev.PkgPath(), MR: m.ID,
		Msg: "Merge !" + strconv.Itoa(m.ID) + ": " + m.Title, Parents: []string{ours.ID, theirs.ID}}
	if len(c.Msg) > MaxMsgBytes {
		c.Msg = c.Msg[:MaxMsgBytes]
	}
	c.Gen = ours.Gen + 1
	if theirs.Gen >= ours.Gen {
		c.Gen = theirs.Gen + 1
	}
	files := inherit(ours)
	fs := m.fileList()
	for _, f := range fs {
		var nf fileEntry
		switch f.Status {
		case fsTheirs:
			tf, _ := theirs.file(f.Path)
			nf = tf
			if tf.Loc == 0 {
				nf.Loc, nf.Manifest = theirs.Seq, ""
			}
			c.Shared += len(r.manifest(tf)) / chunk.EntrySize
		case fsMerged, fsResolved:
			eO, _ := r.entries(ours, f.Path)
			lines := applyDelta(r.linesOf(eO[f.DstPK:f.DstSK]), f.Delta, uint32(c.Seq))
			fc := r.assemble(eO, f.DstPK, f.DstSK, lines, fileChange{})
			nf = fileEntry{Path: f.Path, Lines: fc.lines, Bytes: fc.bytes, Hash: hashOf(fc.manifest), Manifest: fc.manifest}
			c.NewChunks += fc.newChunks
			c.Shared += fc.shared
			c.NewBytes += fc.newBytes
		default:
			panic("redline: unexpected file state in !" + strconv.Itoa(mr))
		}
		files = withFile(files, nf)
		c.Ins += f.Ins
		c.Del += f.Del
	}
	if len(fs) == 1 {
		c.Path = fs[0].Path
	}
	c.Files = files
	c.ID = commitID(c)
	r.storeCommit(c)
	r.seq = c.Seq
	r.refsNew += c.NewChunks
	r.refsShared += c.Shared
	b := r.mustBranch(m.Dst)
	b.Head = c.ID
	r.setBranch(b)
	m.State, m.MergedAs = MRMerged, c.ID
	chain.Emit("MRMerged", "repo", repo, "mr", strconv.Itoa(mr), "commit", hexID(c.ID), "merger", prev.Address().String())
	return hexID(c.ID)
}

// ---------------------------------------------------------------------------
// internals

func (r *Repo) mr(n int) (*MR, bool) {
	if n < 1 || n > len(r.mrs) {
		return nil, false
	}
	return r.mrs[n-1], true
}

func (r *Repo) mustOpenMR(n int) *MR {
	m, ok := r.mr(n)
	if !ok {
		panic("redline: unknown merge request !" + strconv.Itoa(n))
	}
	if m.State != MROpen {
		panic("redline: merge request !" + strconv.Itoa(n) + " is " + m.State)
	}
	return m
}

// staleReason returns "" when the cached merge matches both branch heads.
func (r *Repo) staleReason(m *MR) string {
	src, _ := r.branch(m.Src)
	dst, _ := r.branch(m.Dst)
	switch {
	case dst.Head != m.DstHead:
		return "target " + m.Dst + " moved to " + short(hexID(dst.Head))
	case src.Head != m.SrcHead:
		return "source " + m.Src + " moved to " + short(hexID(src.Head))
	}
	return ""
}

func (r *Repo) mustBeFresh(m *MR) {
	if why := r.staleReason(m); why != "" {
		panic("redline: merge request !" + strconv.Itoa(m.ID) + " is stale (" + why + "); call Refresh")
	}
}

// view builds the policy input for merger.
func (r *Repo) view(m *MR, merger address) policy.MRView {
	v := policy.MRView{Repo: r.ID, Owner: r.Owner, Author: m.Author, Merger: merger,
		OpenedAt: m.ChangedAt, Now: runtime.ChainHeight(), OpenedTime: m.ChangedTime, NowTime: time.Now().Unix()}
	for _, rv := range m.reviewList() {
		if rv.Approve {
			v.Approvals = append(v.Approvals, rv.Reviewer)
		} else {
			v.Rejects = append(v.Rejects, rv.Reviewer)
		}
	}
	return v
}

// computeMR fills the merge cache of m from the current branch heads.
func (r *Repo) computeMR(m *MR) {
	src, dst := r.mustBranch(m.Src), r.mustBranch(m.Dst)
	if src.Head == "" {
		panic("redline: source branch " + m.Src + " has no commits")
	}
	base := r.mergeBase(dst.Head, src.Head)
	if base == src.Head {
		panic("redline: nothing to merge: " + m.Src + " is already in " + m.Dst)
	}
	m.SrcHead, m.DstHead, m.Base, m.ComputedAt = src.Head, dst.Head, base, runtime.ChainHeight()
	theirs := r.loadCommit(src.Head)
	var ours, bc *commit
	if dst.Head != "" {
		ours = r.loadCommit(dst.Head)
	}
	if base != "" {
		bc = r.loadCommit(base)
	}
	var fs []mrFile
	for _, tf := range theirs.Files {
		var of, bf fileEntry
		okO, okB := false, false
		if ours != nil {
			of, okO = ours.file(tf.Path)
		}
		if bc != nil {
			bf, okB = bc.file(tf.Path)
		}
		switch {
		case okO && of.Hash == tf.Hash: // same content on both sides
		case okB && bf.Hash == tf.Hash: // src did not change it
		case !okO || (okB && bf.Hash == of.Hash): // only src changed it
			eO, _ := r.entries(ours, tf.Path)
			eT := chunk.Entries(r.manifest(tf))
			_, ins, del := r.diffEntries(eO, eT)
			fs = append(fs, mrFile{Path: tf.Path, Status: fsTheirs, Lines: tf.Lines, Ins: ins, Del: del})
		default:
			fs = append(fs, r.merge3File(tf.Path, ours, theirs, bc))
		}
	}
	if len(fs) == 0 {
		panic("redline: nothing to merge: " + m.Dst + " already has the content of " + m.Src)
	}
	m.setFiles(fs)
}

// merge3File runs diff3 on the chunks that differ between base, ours and
// theirs. Leading/trailing chunks shared by all three are skipped (the
// leading run never includes a file's last chunk, so it stays a valid
// chunking prefix of the result).
func (r *Repo) merge3File(path string, ours, theirs, bc *commit) mrFile {
	eO, _ := r.entries(ours, path)
	eT, _ := r.entries(theirs, path)
	eB, _ := r.entries(bc, path)
	pre := 0
	for pre < len(eB)-1 && pre < len(eO)-1 && pre < len(eT)-1 && eB[pre].ID == eO[pre].ID && eO[pre].ID == eT[pre].ID {
		pre++
	}
	suf := 0
	for suf < len(eB)-pre && suf < len(eO)-pre && suf < len(eT)-pre &&
		eB[len(eB)-1-suf].ID == eO[len(eO)-1-suf].ID && eO[len(eO)-1-suf].ID == eT[len(eT)-1-suf].ID {
		suf++
	}
	midB := chunk.Texts(r.linesOf(eB[pre : len(eB)-suf]))
	midO := r.linesOf(eO[pre : len(eO)-suf])
	midT := r.linesOf(eT[pre : len(eT)-suf])
	merged, conflicts := merge3.Merge(midB, chunk.Texts(midO), chunk.Texts(midT))
	start := chunk.CountLines(eO[:pre])
	f := mrFile{Path: path, DstPK: pre, DstSK: len(eO) - suf, MidStart: start,
		Lines: start + len(merged) + chunk.CountLines(eO[len(eO)-suf:])}
	edits := diff.Myers(chunk.Texts(midO), merged)
	if len(conflicts) > 0 {
		f.Status, f.Conflicts = fsConflict, len(conflicts)
		f.Delta = encodeDelta(edits, merged, nil)
		return f
	}
	f.Status = fsMerged
	f.Ins, f.Del = diff.Stats(edits)
	f.Delta = encodeDelta(edits, merged, theirsOrigins(merged, midT))
	return f
}

// theirsOrigins gives every merged line that is aligned with a line of
// theirs that line's blame origin, else 0 (the merge commit, assigned at
// Merge). Lines kept from ours take ours' origin in applyDelta instead.
func theirsOrigins(merged []string, midT []chunk.Line) []uint32 {
	out := make([]uint32, len(merged))
	for _, e := range diff.Myers(chunk.Texts(midT), merged) {
		if e.Op == diff.Equal {
			out[e.B] = midT[e.A].Origin
		}
	}
	return out
}

// encodeDelta stores lines (a merged region) as the edit script from ours'
// lines to it: records of (keep k ours lines, drop d ours lines, insert n
// lines), each inserted line as its text and blame origin (0 = the merge
// commit). Only inserted text is stored; kept lines are counts.
func encodeDelta(edits []diff.Edit, lines []string, origins []uint32) string {
	w := pack.NewWriter(16)
	keep, drop := 0, 0
	var ins []int
	flush := func() {
		w.Int(keep)
		w.Int(drop)
		w.Int(len(ins))
		for _, b := range ins {
			w.String(lines[b])
			if origins == nil {
				w.Uvarint(0)
			} else {
				w.Uvarint(uint64(origins[b]))
			}
		}
		keep, drop, ins = 0, 0, ins[:0]
	}
	for _, e := range edits {
		switch e.Op {
		case diff.Equal:
			if drop > 0 || len(ins) > 0 {
				flush()
			}
			keep++
		case diff.Delete:
			drop++
		case diff.Insert:
			ins = append(ins, e.B)
		}
	}
	if keep > 0 || drop > 0 || len(ins) > 0 {
		flush()
	}
	return w.Done()
}

// applyDelta rebuilds the region encoded by encodeDelta from ours' lines.
// Kept lines keep their origin; inserted lines with origin 0 get seq.
func applyDelta(base []chunk.Line, delta string, seq uint32) []chunk.Line {
	out := make([]chunk.Line, 0, len(base))
	rd := pack.NewReader(delta)
	pos := 0
	for !rd.Done() {
		keep, drop, n := rd.Int(), rd.Int(), rd.Int()
		if pos+keep+drop > len(base) {
			panic("redline: corrupt merge delta")
		}
		out = append(out, base[pos:pos+keep]...)
		pos += keep + drop
		for k := 0; k < n; k++ {
			t := rd.String()
			o := uint32(rd.Uvarint())
			if o == 0 {
				o = seq
			}
			out = append(out, chunk.Line{Text: t, Origin: o})
		}
	}
	if pos != len(base) {
		panic("redline: corrupt merge delta")
	}
	return out
}

// region returns the cached merged region of f, rebuilt on dst head lines.
func (r *Repo) region(m *MR, f mrFile) []string {
	eO, _ := r.entries(r.loadCommit(m.DstHead), f.Path)
	return chunk.Texts(applyDelta(r.linesOf(eO[f.DstPK:f.DstSK]), f.Delta, 0))
}

// mergeBase returns the lowest common ancestor of commits a and b ("" if
// none): walk both histories highest generation first; the first commit
// reached from both is a common ancestor with maximal generation.
func (r *Repo) mergeBase(a, b string) string {
	if a == "" || b == "" {
		return ""
	}
	if a == b {
		return a
	}
	cache := map[string]*commit{}
	get := func(id string) *commit {
		c, ok := cache[id]
		if !ok {
			c = r.loadCommit(id)
			cache[id] = c
		}
		return c
	}
	flags := map[string]int{a: 1, b: 2}
	queue := []string{a, b}
	for len(queue) > 0 {
		bi := 0
		for i := 1; i < len(queue); i++ {
			if get(queue[i]).Gen > get(queue[bi]).Gen {
				bi = i
			}
		}
		id := queue[bi]
		queue = append(queue[:bi], queue[bi+1:]...)
		f := flags[id]
		if f == 3 {
			return id
		}
		for _, p := range get(id).Parents {
			if flags[p]|f != flags[p] {
				if flags[p] == 0 {
					queue = append(queue, p)
				}
				flags[p] |= f
			}
		}
	}
	return ""
}

func isMarker(l string) bool {
	return l == merge3.MarkSep || strings.HasPrefix(l, "<<<<<<<") || strings.HasPrefix(l, ">>>>>>>") ||
		strings.HasPrefix(l, "|||||||")
}

// ---------------------------------------------------------------------------
// read API

// MRInfo returns the state of merge request mr: "open", "merged" or
// "closed", unresolved conflicts, approvals, change requests, the merge
// commit id ("" unless merged) and whether the cache is stale.
func MRInfo(repo string, mr int) (state string, conflicts, approvals, rejects int, mergedAs string, stale bool) {
	r := mustRepo(repo)
	m, ok := r.mr(mr)
	if !ok {
		panic("redline: unknown merge request !" + strconv.Itoa(mr))
	}
	for _, rv := range m.reviewList() {
		if rv.Approve {
			approvals++
		} else {
			rejects++
		}
	}
	if m.MergedAs != "" {
		mergedAs = hexID(m.MergedAs)
	}
	return m.State, m.Conflicts, approvals, rejects, mergedAs, m.State == MROpen && r.staleReason(m) != ""
}

// MergeBase returns the merge base of two refs ("" if none).
func MergeBase(repo, a, b string) string {
	r := mustRepo(repo)
	if id := r.mergeBase(r.resolve(a).ID, r.resolve(b).ID); id != "" {
		return hexID(id)
	}
	return ""
}
