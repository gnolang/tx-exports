package sealtree

// SealTree — a public seal set for documents.
//
// Anyone can publish the digest of a document under a short tag. The set has one
// root, recomputed from the leaves on every read, and a member can hand out a
// short path that proves their document is in the set without revealing the rest.
//
// The design decisions that matter are all about what is NOT stored:
//   * no root is stored — it is derived from the leaves on every read, so the page
//     cannot report a root that disagrees with the leaves it holds;
//   * an odd node at any level is carried up unchanged, never duplicated (the
//     duplicate-last shortcut lets two different leaf sets share one root);
//   * every field in a leaf digest is length-prefixed, so ("ab","c") and ("a","bc")
//     cannot hash alike;
//   * a proof carries the side each sibling is on, so a verifier never has to guess
//     whether a promoted node was a left or a right child.

import (
	"crypto/sha256"
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// Leaf is one sealed document: a short tag and the digest of the document.
type Leaf struct {
	Tag    string
	Digest string
	By     string
}

var leaves []Leaf

const (
	stepUp    = "U"   // no sibling at this level: the node was carried up unchanged
	stepLeft  = "L:"  // the sibling goes on the left
	stepRight = "R:"  // the sibling goes on the right
)

func digestOf(s string) string {
	b := sha256.Sum256([]byte(s))
	return hex(b)
}

// leafHash commits to a tag and a digest. Both are length-prefixed so that the
// tag/digest boundary cannot be shifted.
func leafHash(tag, digest string) string {
	return digestOf(strconv.Itoa(len(tag)) + tag + strconv.Itoa(len(digest)) + digest)
}

// combine commits to two children and to their order: swapping them changes the parent.
func combine(left, right string) string {
	return digestOf("n" + strconv.Itoa(len(left)) + left + right)
}

func find(tag string) int {
	for i := 0; i < len(leaves); i++ {
		if leaves[i].Tag == tag {
			return i
		}
	}
	return -1
}

// levels builds every level of the tree from the current leaves. Level 0 is the
// leaves themselves; the last level holds the root.
func levels() [][]string {
	cur := make([]string, 0, len(leaves))
	for i := 0; i < len(leaves); i++ {
		cur = append(cur, leafHash(leaves[i].Tag, leaves[i].Digest))
	}
	out := [][]string{cur}
	for len(cur) > 1 {
		nxt := make([]string, 0, (len(cur)+1)/2)
		i := 0
		for ; i+1 < len(cur); i += 2 {
			nxt = append(nxt, combine(cur[i], cur[i+1]))
		}
		if i < len(cur) {
			nxt = append(nxt, cur[i]) // carried up unchanged, never duplicated
		}
		cur = nxt
		out = append(out, cur)
	}
	return out
}

// Root is the commitment to the whole set, or "" when the set is empty.
func Root() string {
	ls := levels()
	if len(ls[0]) == 0 {
		return ""
	}
	return ls[len(ls)-1][0]
}

func Count() int { return len(leaves) }

func TagAt(i int) string {
	if i < 0 || i >= len(leaves) {
		return ""
	}
	return leaves[i].Tag
}

func DigestOf(tag string) string {
	i := find(tag)
	if i < 0 {
		return ""
	}
	return leaves[i].Digest
}

func AuthorOf(tag string) string {
	i := find(tag)
	if i < 0 {
		return ""
	}
	return leaves[i].By
}

// Register seals a document digest under a tag and returns the new leaf count.
// A tag is sealed once: re-sealing it would make "proof for tag X" ambiguous.
func Register(cur realm, tag, digest string) int {
	if tag == "" {
		panic("sealtree: empty tag")
	}
	if digest == "" {
		panic("sealtree: empty digest")
	}
	if find(tag) >= 0 {
		panic("sealtree: tag already sealed: " + tag)
	}
	by := unsafe.CurrentRealm().Address().String()
	leaves = append(leaves, Leaf{tag, digest, by})
	return len(leaves)
}

// Prove returns the inclusion path for a sealed tag, bottom-up. Each step says
// which side the sibling is on, or "U" when the node had no sibling at that level.
// An unsealed tag has an empty path.
func Prove(tag string) []string {
	i := find(tag)
	if i < 0 {
		return []string{}
	}
	ls := levels()
	path := []string{}
	for d := 0; d < len(ls)-1; d++ {
		level := ls[d]
		sib := i ^ 1
		if sib >= len(level) {
			path = append(path, stepUp)
		} else if sib < i {
			path = append(path, stepLeft+level[sib])
		} else {
			path = append(path, stepRight+level[sib])
		}
		i = i / 2
	}
	return path
}

func foldPath(leaf string, path []string) string {
	cur := leaf
	for k := 0; k < len(path); k++ {
		s := path[k]
		if s == stepUp {
			// carried up unchanged
		} else if strings.HasPrefix(s, stepLeft) {
			cur = combine(strings.TrimPrefix(s, stepLeft), cur)
		} else if strings.HasPrefix(s, stepRight) {
			cur = combine(cur, strings.TrimPrefix(s, stepRight))
		} else {
			return ""
		}
	}
	return cur
}

// VerifyProof folds the path from the given digest up to the current root.
// It is false for an unsealed tag, for a digest other than the sealed one, and
// for any path whose steps were edited.
func VerifyProof(tag, digest string, path []string) bool {
	if len(leaves) == 0 {
		return false
	}
	if find(tag) < 0 {
		return false
	}
	return foldPath(leafHash(tag, digest), path) == Root()
}

func Render(path string) string {
	s := "# SealTree\n\n"
	s += "A public seal set. Publish a document's digest under a tag; later, prove that\n"
	s += "document is in the set without revealing the other documents.\n\n"
	s += "* seals: " + strconv.Itoa(len(leaves)) + "\n"
	r := Root()
	if r == "" {
		s += "* root: (empty set)\n"
	} else {
		s += "* root: " + r + "\n"
	}
	if path == "" {
		if len(leaves) == 0 {
			s += "\nNo seals yet.\n"
			return s
		}
		s += "\n| # | tag | digest | sealed by |\n| --- | --- | --- | --- |\n"
		for i := 0; i < len(leaves); i++ {
			l := leaves[i]
			s += "| " + strconv.Itoa(i+1) + " | " + l.Tag + " | " + short(l.Digest) +
				" | " + short(l.By) + " |\n"
		}
		s += "\nThe root is recomputed from these leaves on every read; it is never stored.\n"
		return s
	}
	i := find(path)
	if i < 0 {
		s += "\nNo seal tagged `" + path + "`.\n"
		return s
	}
	l := leaves[i]
	p := Prove(l.Tag)
	s += "\n## seal `" + l.Tag + "`\n\n"
	s += "* digest: " + l.Digest + "\n"
	s += "* sealed by: " + l.By + "\n"
	s += "* proof steps: " + strconv.Itoa(len(p)) + "\n"
	s += "* proof verifies against the current root: " + yesNo(VerifyProof(l.Tag, l.Digest, p)) + "\n"
	return s
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

func short(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}

func hex(b [32]byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, 64)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&15]
	}
	return string(out)
}
