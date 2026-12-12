// Package chunk splits a document's lines into content-defined chunks
// (the rsync/restic idea applied to lines) and identifies each chunk by
// sha256 of its text.
//
// A chunk ends after a line whose sha256 first byte satisfies
// b&(AvgLines-1) == 0 (expected AvgLines lines per chunk), bounded by
// MinLines and MaxLines, and at end of file. Because boundaries depend
// only on line content, editing one line changes only the chunk(s) around
// it; every other chunk keeps its id and is shared between versions.
//
// Phase 2 (SPIKES.md "Phase 2 optimization") made three changes, all
// driven by measured gas and storage on gno v1.8.1:
//
//  1. A manifest entry carries the chunk's byte length and line count
//     (35 bytes: 32-byte id, uint16 bytes, uint8 lines). With the lengths,
//     MatchEnds finds the unchanged leading and trailing chunks of a new
//     file version by hashing slices of it (native sha256, ~10 gas/byte)
//     instead of splitting it into lines (~1,050 gas/byte in the VM).
//  2. Resplit re-chunks only the changed middle and stops as soon as a cut
//     lands on an old chunk boundary. The result is identical to chunking
//     the whole file from scratch (TestResplitIsCanonical).
//  3. A chunk is stored as one packed string (Record): varint line count,
//     run-length encoded per-line origins, then the text.
package chunk

import (
	"crypto/sha256"
	"encoding/hex"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/pack"
)

const (
	AvgLines  = 8  // power of two
	MinLines  = 2  // never cut before this many lines (unless EOF)
	MaxLines  = 32 // always cut at this many lines
	IDSize    = 32 // bytes in a chunk id
	EntrySize = 35 // bytes per manifest entry: id + uint16 bytes + uint8 lines
	// MaxChunkBytes bounds a chunk's text so its length fits the uint16 in
	// a manifest entry. Callers must keep lines <= MaxChunkBytes/MaxLines.
	MaxChunkBytes = 65535
)

// Line is one line of a document with the sequence number of the commit
// that introduced it (used for blame).
type Line struct {
	Text   string
	Origin uint32
}

// Chunk is a run of lines. ID is sha256(Text) as 32 raw bytes, so it can
// be used directly as a store key and concatenated into a manifest.
type Chunk struct {
	ID    string // 32 raw bytes
	Text  string // lines joined with "\n" (no trailing newline)
	Lines []Line
}

// N is the number of lines.
func (c *Chunk) N() int { return len(c.Lines) }

// Entry is one manifest entry.
type Entry struct {
	ID    string
	Bytes int // len(Text)
	Lines int
}

// Entry returns the manifest entry of c.
func (c *Chunk) Entry() Entry { return Entry{ID: c.ID, Bytes: len(c.Text), Lines: len(c.Lines)} }

// IsBoundary reports whether a chunk may end after this line.
func IsBoundary(line string) bool {
	h := sha256.Sum256([]byte(line))
	return h[0]&(AvgLines-1) == 0
}

// Cut reports whether a chunk of n lines ending with `line` ends here
// (end of file aside).
func Cut(n int, line string) bool {
	return n >= MaxLines || (n >= MinLines && IsBoundary(line))
}

// Split cuts lines into chunks from scratch (the canonical chunking).
func Split(lines []Line) []*Chunk {
	var out []*Chunk
	start := 0
	for i := range lines {
		if i == len(lines)-1 || Cut(i-start+1, lines[i].Text) {
			out = append(out, New(lines[start:i+1]))
			start = i + 1
		}
	}
	return out
}

// Resplit chunks `mid`, the changed lines that follow a run of unchanged
// leading chunks, and resynchronises with `suffix`, the unchanged
// trailing entries of the old version. When the last cut does not land
// exactly at the end of mid, it pulls the lines of the next suffix chunk
// (via load) and continues, until a cut coincides with the end of an old
// chunk or the file ends. Returns the new chunks and how many suffix
// entries were consumed; the caller reuses suffix[consumed:] unchanged.
//
// Precondition: the leading chunks ended with a content cut (not an
// end-of-file cut), which MatchEnds guarantees.
func Resplit(mid []Line, suffix []Entry, load func(Entry) []Line) ([]*Chunk, int) {
	var out []*Chunk
	buf := mid
	start, consumed := 0, 0
	for i := 0; ; {
		if i == len(buf) {
			if start == i {
				break // aligned with an old boundary (or nothing left)
			}
			if consumed == len(suffix) {
				out = append(out, New(buf[start:i])) // end of file
				break
			}
			// copy before appending: buf may alias the caller's mid
			nb := make([]Line, len(buf), len(buf)+suffix[consumed].Lines)
			copy(nb, buf)
			buf = append(nb, load(suffix[consumed])...)
			consumed++
			continue
		}
		if Cut(i-start+1, buf[i].Text) {
			out = append(out, New(buf[start:i+1]))
			start = i + 1
		}
		i++
	}
	return out, consumed
}

// New builds a chunk from lines.
func New(lines []Line) *Chunk {
	n := 0
	for _, l := range lines {
		n += len(l.Text) + 1
	}
	b := make([]byte, 0, n)
	for i, l := range lines {
		if i > 0 {
			b = append(b, '\n')
		}
		b = append(b, l.Text...)
	}
	text := string(b)
	ls := make([]Line, len(lines))
	copy(ls, lines)
	return &Chunk{ID: IDOf(text), Text: text, Lines: ls}
}

// IDOf returns sha256(text) as 32 raw bytes.
func IDOf(text string) string {
	h := sha256.Sum256([]byte(text))
	return string(h[:])
}

// Hex returns the hex form of a raw id.
func Hex(id string) string { return hex.EncodeToString([]byte(id)) }

// ---- records

// Record packs a chunk for storage:
//
//	varint lines | varint runs | runs x (varint count, varint origin) | text
//
// Origins are run-length encoded: a fresh chunk usually has 1-3 runs, so
// 8 lines of blame data take ~6 bytes instead of 32.
func (c *Chunk) Record() string {
	w := pack.NewWriter(len(c.Text) + 16)
	w.Int(len(c.Lines))
	runs := 0
	for i := range c.Lines {
		if i == 0 || c.Lines[i].Origin != c.Lines[i-1].Origin {
			runs++
		}
	}
	w.Int(runs)
	for i := 0; i < len(c.Lines); {
		j := i
		for j < len(c.Lines) && c.Lines[j].Origin == c.Lines[i].Origin {
			j++
		}
		w.Int(j - i)
		w.Uvarint(uint64(c.Lines[i].Origin))
		i = j
	}
	w.Raw(c.Text)
	return w.Done()
}

// RecordText returns the text stored in a record without unpacking lines.
func RecordText(rec string) string {
	r := pack.NewReader(rec)
	r.Int()
	runs := r.Int()
	for i := 0; i < runs; i++ {
		r.Uvarint()
		r.Uvarint()
	}
	return r.Rest()
}

// Decode unpacks a record into lines (the only per-byte scan: ~1,050 gas
// per byte of text).
func Decode(rec string) []Line {
	r := pack.NewReader(rec)
	n := r.Int()
	runs := r.Int()
	origins := make([]uint32, 0, n)
	for i := 0; i < runs; i++ {
		cnt := r.Int()
		o := uint32(r.Uvarint())
		for k := 0; k < cnt; k++ {
			origins = append(origins, o)
		}
	}
	texts := SplitText(r.Rest())
	if len(texts) != n || len(origins) != n {
		panic("chunk: corrupt record")
	}
	out := make([]Line, n)
	for i := range out {
		out[i] = Line{Text: texts[i], Origin: origins[i]}
	}
	return out
}

// SplitText splits s on "\n" (every separator yields a line, so "" is one
// empty line and "a\n" is ["a", ""]).
func SplitText(s string) []string {
	out := make([]string, 0, AvgLines)
	start := 0
	for i, c := range []byte(s) {
		if c == '\n' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}

// ---- manifests

// Manifest concatenates the entries of cs.
func Manifest(cs []*Chunk) string {
	es := make([]Entry, len(cs))
	for i, c := range cs {
		es[i] = c.Entry()
	}
	return EncodeEntries(es)
}

// EncodeEntries packs entries, EntrySize bytes each.
func EncodeEntries(es []Entry) string {
	b := make([]byte, 0, EntrySize*len(es))
	for _, e := range es {
		if len(e.ID) != IDSize || e.Bytes < 0 || e.Bytes > MaxChunkBytes || e.Lines < 1 || e.Lines > 255 {
			panic("chunk: bad manifest entry")
		}
		b = append(b, e.ID...)
		b = append(b, byte(e.Bytes>>8), byte(e.Bytes), byte(e.Lines))
	}
	return string(b)
}

// Entries unpacks a manifest.
func Entries(manifest string) []Entry {
	if len(manifest)%EntrySize != 0 {
		panic("chunk: corrupt manifest")
	}
	n := len(manifest) / EntrySize
	out := make([]Entry, n)
	b := []byte(manifest)
	for i := 0; i < n; i++ {
		o := i * EntrySize
		out[i] = Entry{
			ID:    manifest[o : o+IDSize],
			Bytes: int(b[o+IDSize])<<8 | int(b[o+IDSize+1]),
			Lines: int(b[o+IDSize+2]),
		}
	}
	return out
}

// CountLines sums the line counts of entries.
func CountLines(es []Entry) int {
	n := 0
	for _, e := range es {
		n += e.Lines
	}
	return n
}

// MatchEnds compares a new file version with the entries of the old one
// without splitting it into lines. content must be empty or end with
// "\n". It returns:
//
//	pk, off: old[:pk] are the leading chunks found unchanged; they cover
//	         content[:off]
//	sk, end: old[sk:] are the trailing chunks found unchanged; they cover
//	         content[end:]
//
// so only content[off:end] and old[pk:sk] need line-level work. A leading
// match never includes the old file's last chunk unless it also ends the
// new file, because that chunk was cut by end of file, not by content.
func MatchEnds(content string, old []Entry) (pk, off, sk, end int) {
	for pk < len(old) {
		e := old[pk]
		stop := off + e.Bytes // index of the '\n' ending the chunk
		if stop >= len(content) || content[stop] != '\n' {
			break
		}
		if pk == len(old)-1 && stop+1 != len(content) {
			break
		}
		if IDOf(content[off:stop]) != e.ID {
			break
		}
		off = stop + 1
		pk++
	}
	sk, end = len(old), len(content)
	for sk > pk {
		e := old[sk-1]
		start := end - 1 - e.Bytes
		if start < off || (start > off && content[start-1] != '\n') {
			break
		}
		if IDOf(content[start:end-1]) != e.ID {
			break
		}
		end = start
		sk--
	}
	return
}

// CommonEnds returns how many leading entries a and b share (never
// counting the last entry of either) and how many trailing entries they
// share beyond those. Used to diff two stored versions chunk-wise.
func CommonEnds(a, b []Entry) (pre, suf int) {
	for pre < len(a)-1 && pre < len(b)-1 && a[pre].ID == b[pre].ID {
		pre++
	}
	for suf < len(a)-pre && suf < len(b)-pre && a[len(a)-1-suf].ID == b[len(b)-1-suf].ID {
		suf++
	}
	return
}

// ---- helpers

// FromStrings wraps plain lines with a single origin.
func FromStrings(lines []string, origin uint32) []Line {
	out := make([]Line, len(lines))
	for i, l := range lines {
		out[i] = Line{Text: l, Origin: origin}
	}
	return out
}

// Texts drops origins.
func Texts(lines []Line) []string {
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = l.Text
	}
	return out
}
