package redline

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/chunk"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/pack"
)

// Storage layout (Phase 2, SPIKES.md "Phase 2 optimization").
//
// Each repo has ONE keyed object store: NumBuckets lazily created
// map[string]string buckets. Keys are a 1-byte kind + 32-byte raw sha256:
//
//	"c" + commit id -> commit record (encodeCommit)
//	"k" + chunk id  -> chunk record  (chunk.(*Chunk).Record)
//
// The bucket is chosen by the second key byte (the first id byte), so
// commits and chunks spread evenly. Measured on gnodev: one map entry
// costs ~130 bytes of overhead, an avl.Tree entry ~2,100 bytes (the tree
// is copy-on-write, so every insert writes a new leaf, a new inner node
// and a fresh copy of the whole path). Buckets keep the bytes rewritten
// per insert at ~1/16 of the store.
//
// The Phase 1 bySeq tree is replaced by Repo.seqIDs, a string holding the
// raw id of commit s at [(s-1)*32 : s*32]: +32 bytes per commit.
const NumBuckets = 16

const (
	kindCommit = "c"
	kindChunk  = "k"
)

func (r *Repo) bucket(key string, create bool) map[string]string {
	i := int(key[1]) & (NumBuckets - 1)
	if r.objs[i] == nil && create {
		r.objs[i] = map[string]string{}
	}
	return r.objs[i]
}

func (r *Repo) get(key string) (string, bool) {
	b := r.bucket(key, false)
	if b == nil {
		return "", false
	}
	v, ok := b[key]
	return v, ok
}

func (r *Repo) put(key, val string) { r.bucket(key, true)[key] = val }

// ---- commits

// commit is the decoded form of a commit record (never stored as a struct).
type commit struct {
	ID        string // 32 raw bytes
	Seq, Gen  int
	Height    int64
	Time      int64 // unix seconds (block time)
	Parents   []string
	Author    address
	AuthorPkg string // "" for a user, else the calling realm's pkgpath
	Msg       string
	Path      string // the path this commit changed ("" for a merge)
	Ins, Del  int    // line stats vs first parent
	NewChunks int    // chunks this commit added to the store
	Shared    int    // chunks of changed files reused from the store
	NewBytes  int    // bytes of chunk records added (keys included)
	MR        int    // merge request number for a merge commit, else 0
	Files     []fileEntry
}

// fileEntry is one path in a commit's tree. The manifest is stored only in
// the commit that changed the file (Loc == 0); later commits keep a
// reference: Loc = seq of the commit holding it, plus its sha256.
type fileEntry struct {
	Path     string
	Lines    int
	Bytes    int
	Hash     string // sha256(manifest), 32 raw bytes
	Loc      int    // 0: manifest inline; else seq of the commit storing it
	Manifest string // set when Loc == 0
}

const commitVersion = 1

func encodeCommit(c *commit) string {
	w := pack.NewWriter(256)
	w.Byte(commitVersion)
	w.Int(c.Seq)
	w.Int(c.Gen)
	w.Uvarint(uint64(c.Height))
	w.Uvarint(uint64(c.Time))
	w.Int(len(c.Parents))
	for _, p := range c.Parents {
		w.Raw(p)
	}
	w.String(c.Author.String())
	w.String(c.AuthorPkg)
	w.String(c.Msg)
	w.String(c.Path)
	w.Int(c.Ins)
	w.Int(c.Del)
	w.Int(c.NewChunks)
	w.Int(c.Shared)
	w.Int(c.NewBytes)
	w.Int(c.MR)
	w.Int(len(c.Files))
	for _, f := range c.Files {
		w.String(f.Path)
		w.Int(f.Lines)
		w.Int(f.Bytes)
		w.Raw(f.Hash)
		w.Int(f.Loc)
		if f.Loc == 0 {
			w.String(f.Manifest)
		}
	}
	return w.Done()
}

func decodeCommit(id, rec string) *commit {
	rd := pack.NewReader(rec)
	if rd.Byte() != commitVersion {
		panic("redline: unknown commit record version")
	}
	c := &commit{ID: id}
	c.Seq = rd.Int()
	c.Gen = rd.Int()
	c.Height = int64(rd.Uvarint())
	c.Time = int64(rd.Uvarint())
	np := rd.Int()
	for i := 0; i < np; i++ {
		c.Parents = append(c.Parents, rd.Raw(32))
	}
	c.Author = address(rd.String())
	c.AuthorPkg = rd.String()
	c.Msg = rd.String()
	c.Path = rd.String()
	c.Ins = rd.Int()
	c.Del = rd.Int()
	c.NewChunks = rd.Int()
	c.Shared = rd.Int()
	c.NewBytes = rd.Int()
	c.MR = rd.Int()
	nf := rd.Int()
	c.Files = make([]fileEntry, nf)
	for i := range c.Files {
		f := fileEntry{Path: rd.String(), Lines: rd.Int(), Bytes: rd.Int(), Hash: rd.Raw(32), Loc: rd.Int()}
		if f.Loc == 0 {
			f.Manifest = rd.String()
		}
		c.Files[i] = f
	}
	return c
}

func (r *Repo) loadCommit(id string) *commit {
	rec, ok := r.get(kindCommit + id)
	if !ok {
		panic("redline: missing commit " + hex.EncodeToString([]byte(id)))
	}
	return decodeCommit(id, rec)
}

func (r *Repo) commitAtSeq(seq int) *commit {
	if seq < 1 || seq*32 > len(r.seqIDs) {
		panic("redline: no commit with seq " + strconv.Itoa(seq))
	}
	return r.loadCommit(r.seqIDs[(seq-1)*32 : seq*32])
}

func (r *Repo) idAtSeq(seq int) string {
	if seq < 1 || seq*32 > len(r.seqIDs) {
		return ""
	}
	return r.seqIDs[(seq-1)*32 : seq*32]
}

func (r *Repo) storeCommit(c *commit) {
	r.put(kindCommit+c.ID, encodeCommit(c))
	r.seqIDs += c.ID
}

// commitID = sha256(parents | 0 | root | 0 | author | 0 | msg | 0 | height | 0 | seq),
// root = sha256 of every (path, 0, sha256(manifest), 0).
func commitID(c *commit) string {
	w := pack.NewWriter(64 * len(c.Files))
	for _, f := range c.Files {
		w.Raw(f.Path)
		w.Byte(0)
		w.Raw(f.Hash)
		w.Byte(0)
	}
	root := sha256.Sum256([]byte(w.Done()))
	w = pack.NewWriter(256)
	for _, p := range c.Parents {
		w.Raw(p)
	}
	w.Byte(0)
	w.Raw(string(root[:]))
	w.Byte(0)
	w.Raw(c.Author.String())
	w.Byte(0)
	w.Raw(c.Msg)
	w.Byte(0)
	w.Raw(strconv.FormatInt(c.Height, 10))
	w.Byte(0)
	w.Raw(strconv.Itoa(c.Seq))
	h := sha256.Sum256([]byte(w.Done()))
	return string(h[:])
}

func (c *commit) file(path string) (fileEntry, bool) {
	for _, f := range c.Files {
		if f.Path == path {
			return f, true
		}
	}
	return fileEntry{}, false
}

// manifest returns the manifest of f as listed in commit c.
func (r *Repo) manifest(f fileEntry) string {
	if f.Loc == 0 {
		return f.Manifest
	}
	holder := r.commitAtSeq(f.Loc)
	hf, ok := holder.file(f.Path)
	if !ok || hf.Loc != 0 {
		panic("redline: broken manifest reference for " + f.Path)
	}
	return hf.Manifest
}

func (r *Repo) entries(c *commit, path string) ([]chunk.Entry, bool) {
	if c == nil {
		return nil, false
	}
	f, ok := c.file(path)
	if !ok {
		return nil, false
	}
	return chunk.Entries(r.manifest(f)), true
}

// ---- chunks

func (r *Repo) chunkRecord(id string) string {
	rec, ok := r.get(kindChunk + id)
	if !ok {
		panic("redline: missing chunk " + chunk.Hex(id))
	}
	return rec
}

func (r *Repo) loadLines(e chunk.Entry) []chunk.Line { return chunk.Decode(r.chunkRecord(e.ID)) }

func (r *Repo) linesOf(es []chunk.Entry) []chunk.Line {
	var out []chunk.Line
	for _, e := range es {
		out = append(out, r.loadLines(e)...)
	}
	return out
}

// textOf concatenates chunk texts: no per-line work at all.
func (r *Repo) textOf(es []chunk.Entry) string {
	n := 0
	for _, e := range es {
		n += e.Bytes + 1
	}
	b := make([]byte, 0, n)
	for _, e := range es {
		b = append(b, chunk.RecordText(r.chunkRecord(e.ID))...)
		b = append(b, '\n')
	}
	return string(b)
}

// storeChunk adds c unless a chunk with the same id exists. Returns the
// bytes added (0 when shared).
func (r *Repo) storeChunk(c *chunk.Chunk) int {
	key := kindChunk + c.ID
	if _, ok := r.get(key); ok {
		return 0
	}
	rec := c.Record()
	r.put(key, rec)
	r.nChunks++
	n := len(key) + len(rec)
	r.chunkBytes += n
	return n
}

// ---- branches and signatures (small maps of packed strings)

type branchRef struct {
	Name      string
	Head      string // raw commit id, "" until the first commit
	Creator   address
	CreatedAt int64
}

func encodeBranch(b branchRef) string {
	w := pack.NewWriter(80)
	w.String(b.Head)
	w.String(b.Creator.String())
	w.Uvarint(uint64(b.CreatedAt))
	return w.Done()
}

func (r *Repo) branch(name string) (branchRef, bool) {
	rec, ok := r.refs[name]
	if !ok {
		return branchRef{}, false
	}
	rd := pack.NewReader(rec)
	return branchRef{Name: name, Head: rd.String(), Creator: address(rd.String()), CreatedAt: int64(rd.Uvarint())}, true
}

func (r *Repo) setBranch(b branchRef) { r.refs[b.Name] = encodeBranch(b) }

type signature struct {
	Signer  address
	PkgPath string
	Commit  string // raw id
	Height  int64
}

func (r *Repo) signature(who address) (signature, bool) {
	rec, ok := r.sigs[who.String()]
	if !ok {
		return signature{}, false
	}
	rd := pack.NewReader(rec)
	return signature{Signer: who, Commit: rd.Raw(32), PkgPath: rd.String(), Height: int64(rd.Uvarint())}, true
}

func (r *Repo) setSignature(s signature) {
	w := pack.NewWriter(64)
	w.Raw(s.Commit)
	w.String(s.PkgPath)
	w.Uvarint(uint64(s.Height))
	r.sigs[s.Signer.String()] = w.Done()
}

// ---- ids

func hexID(raw string) string { return hex.EncodeToString([]byte(raw)) }

func short(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}
