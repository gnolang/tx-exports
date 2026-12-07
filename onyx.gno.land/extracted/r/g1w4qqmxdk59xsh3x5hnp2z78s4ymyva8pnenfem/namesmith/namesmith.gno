package namesmith

// Namesmith — hierarchical names where only the owner of a node may mint a
// child, and the name a caller resolves is exactly the path they typed.
//
// Name registries fail in two ways that both look like success from the outside:
//
//   * a dotted label smuggled into one Claim ("b.c" minted under "a") makes two
//     different paths resolve to one node, so the buyer of "a.b.c" is shown a
//     node that was never minted under "a.b". Claim rejects any label containing
//     "." or "/", so the only way to make "a.b.c" is to own "a", then "a.b".
//   * resolution that walks from the leaves, or that re-joins the typed labels
//     without checking each step, resolves "b.c" to a node whose parent chain is
//     not "b". Resolve walks from the root one label at a time and refuses an
//     unknown or empty segment.
//
// Ownership is what confers the right to mint: Transfer moves that right with the
// node, so an owner cannot be left minting children of a name they sold.

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// MaxDepth is the deepest path allowed, counted in labels below the root. The
// root itself is depth 0.
const MaxDepth = 6

// Node is one label. nodes[0] is the root: label "", full "", parent -1.
type Node struct {
	Label  string
	Full   string
	Owner  string
	Parent int
}

var nodes []Node

// Init creates the root and fixes its owner. It can run once.
func Init(cur realm, owner string) {
	if len(nodes) != 0 {
		panic("namesmith: already initialised")
	}
	if owner == "" {
		panic("namesmith: empty owner")
	}
	nodes = append(nodes, Node{Label: "", Full: "", Owner: owner, Parent: -1})
}

func mustInit() {
	if len(nodes) == 0 {
		panic("namesmith: call Init first")
	}
}

func childOf(parent int, label string) int {
	for i := 1; i < len(nodes); i++ {
		if nodes[i].Parent == parent && nodes[i].Label == label {
			return i
		}
	}
	return -1
}

func fullOf(parent int, label string) string {
	if nodes[parent].Full == "" {
		return label
	}
	return nodes[parent].Full + "." + label
}

// Claim mints a child of parent and gives it to owner. Only the caller who owns
// parent may do it, and label must be a single label: no dot, no slash, no space.
func Claim(cur realm, parent int, label, owner string) int {
	mustInit()
	if parent < 0 || parent >= len(nodes) {
		panic("namesmith: no such parent")
	}
	if unsafe.CurrentRealm().Address().String() != nodes[parent].Owner {
		panic("namesmith: only the owner of the parent can mint a child")
	}
	if label == "" {
		panic("namesmith: empty label")
	}
	if strings.Contains(label, ".") || strings.Contains(label, "/") ||
		strings.Contains(label, " ") {
		panic("namesmith: a label cannot contain a dot, a slash or a space")
	}
	if len(label) > 32 {
		panic("namesmith: label longer than 32 bytes")
	}
	if owner == "" {
		panic("namesmith: empty owner")
	}
	if depthOfNode(parent)+1 > MaxDepth {
		panic("namesmith: path deeper than MaxDepth")
	}
	if childOf(parent, label) >= 0 {
		panic("namesmith: that label is already taken under this parent")
	}
	nodes = append(nodes, Node{Label: label, Full: fullOf(parent, label), Owner: owner, Parent: parent})
	return len(nodes) - 1
}

// Resolve walks the typed path from the root, one label at a time. A path with an
// empty segment, or a segment nobody minted, resolves to -1.
func Resolve(path string) int {
	if len(nodes) == 0 {
		return -1
	}
	if path == "" {
		return 0
	}
	at := 0
	for _, seg := range strings.Split(path, ".") {
		if seg == "" {
			return -1
		}
		at = childOf(at, seg)
		if at < 0 {
			return -1
		}
	}
	return at
}

// Transfer hands a node, and with it the right to mint below it, to a new owner.
func Transfer(cur realm, path, to string) {
	idx := Resolve(path)
	if idx < 0 {
		panic("namesmith: no such name: " + path)
	}
	if unsafe.CurrentRealm().Address().String() != nodes[idx].Owner {
		panic("namesmith: only the owner can transfer a name")
	}
	if to == "" {
		panic("namesmith: empty new owner")
	}
	nodes[idx].Owner = to
}

// ---- reads ----------------------------------------------------------------

func Count() int { return len(nodes) }

func depthOfNode(i int) int {
	n := 0
	for i > 0 {
		i = nodes[i].Parent
		n++
	}
	return n
}

func OwnerOf(path string) string {
	idx := Resolve(path)
	if idx < 0 {
		return ""
	}
	return nodes[idx].Owner
}

func FullAt(i int) string {
	if i < 0 || i >= len(nodes) {
		return ""
	}
	return nodes[i].Full
}

func LabelAt(i int) string {
	if i < 0 || i >= len(nodes) {
		return ""
	}
	return nodes[i].Label
}

func OwnerAt(i int) string {
	if i < 0 || i >= len(nodes) {
		return ""
	}
	return nodes[i].Owner
}

func ParentAt(i int) int {
	if i < 0 || i >= len(nodes) {
		return -1
	}
	return nodes[i].Parent
}

func DepthOf(path string) int {
	idx := Resolve(path)
	if idx < 0 {
		return -1
	}
	return depthOfNode(idx)
}

// ---- view -----------------------------------------------------------------

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func Render(path string) string {
	s := "# Namesmith\n\nA name is a path of labels. Only the owner of a name can mint a label\n"
	s += "below it, a label may not contain a dot, and resolution walks the typed\n"
	s += "path from the root one label at a time.\n\n"
	if len(nodes) == 0 {
		s += "Not initialised yet.\n"
		return s
	}
	s += "* root owner: " + short(nodes[0].Owner) + "\n"
	s += "* nodes: " + strconv.Itoa(len(nodes)) + "   max depth: " + strconv.Itoa(MaxDepth) + "\n\n"
	if path != "" {
		idx := Resolve(path)
		if idx < 0 {
			s += "No name `" + path + "`.\n"
			return s
		}
		s += "## " + displayOf(nodes[idx].Full) + "\n\n"
		s += "* owner: " + nodes[idx].Owner + "\n"
		s += "* depth: " + strconv.Itoa(depthOfNode(idx)) + "\n"
		return s
	}
	s += "| name | owner | depth |\n| --- | --- | --- |\n"
	for i := 0; i < len(nodes); i++ {
		s += "| " + displayOf(nodes[i].Full) + " | " + short(nodes[i].Owner) + " | " +
			strconv.Itoa(depthOfNode(i)) + " |\n"
	}
	s += "\nThe root is the empty name; `a.b` exists only if `a` exists and `a.b` was\nminted under it.\n"
	return s
}

func displayOf(full string) string {
	if full == "" {
		return "(root)"
	}
	return full
}
