package mpt

import "crypto/keccak256"

// A trie node is one of three shapes. A branch node holds sixteen children and
// one value, a leaf node holds a path and a value, and an extension node holds a
// path and one child. The path is a sequence of nibbles, packed two per byte
// with a terminator flag, which is the hex prefix encoding below.

// ToNibbles splits a byte string into nibbles, high nibble first. A trie walks
// keys as nibbles, so every account and storage proof key starts here.
func ToNibbles(b []byte) []byte {
	out := make([]byte, 0, len(b)*2)
	for i := 0; i < len(b); i++ {
		out = append(out, b[i]>>4, b[i]&0x0f)
	}
	return out
}

// FromNibbles packs nibbles into bytes. The length must be even.
func FromNibbles(ns []byte) ([]byte, bool) {
	if len(ns)%2 != 0 {
		return nil, false
	}
	out := make([]byte, len(ns)/2)
	for i := 0; i < len(out); i++ {
		hi := ns[2*i]
		lo := ns[2*i+1]
		if hi > 0x0f || lo > 0x0f {
			return nil, false
		}
		out[i] = hi<<4 | lo
	}
	return out, true
}

// DecodePath decodes the hex prefix path of a leaf or extension node. The high
// nibble of the first byte carries the terminator flag, which is 0 for an even
// extension, 1 for an odd extension, 2 for an even leaf, and 3 for an odd leaf.
func DecodePath(b []byte) (path []byte, leaf bool, ok bool) {
	if len(b) == 0 {
		return nil, false, false
	}
	flag := b[0] >> 4
	if flag > 3 {
		return nil, false, false
	}
	odd := flag&1 == 1
	leaf = flag&2 == 2
	path = make([]byte, 0, len(b)*2)
	if odd {
		path = append(path, b[0]&0x0f)
	} else if b[0]&0x0f != 0 {
		// An even path must leave the low nibble of the flag byte at zero.
		return nil, false, false
	}
	rest := b[1:]
	for i := 0; i < len(rest); i++ {
		path = append(path, rest[i]>>4, rest[i]&0x0f)
	}
	return path, leaf, true
}

// EncodePath applies the hex prefix encoding to a nibble path.
func EncodePath(ns []byte, leaf bool) []byte {
	flag := byte(0)
	if leaf {
		flag = 2
	}
	odd := len(ns)%2 == 1
	if odd {
		flag++
	}
	out := make([]byte, 0, len(ns)/2+1)
	if odd {
		out = append(out, flag<<4|ns[0])
		ns = ns[1:]
	} else {
		out = append(out, flag<<4)
	}
	for i := 0; i+1 < len(ns); i += 2 {
		out = append(out, ns[i]<<4|ns[i+1])
	}
	return out
}

// Keccak returns the 32 byte Keccak-256 digest of the input. Ethereum hashes
// trie nodes with the legacy Keccak-256 padding, not with NIST SHA3-256.
func Keccak(b []byte) []byte {
	sum := keccak256.Sum256(b)
	out := make([]byte, 32)
	for i := 0; i < 32; i++ {
		out[i] = sum[i]
	}
	return out
}

// EmptyRoot returns the state root of an empty trie, which is the Keccak-256
// digest of the RLP encoding of the empty string.
func EmptyRoot() []byte {
	return Keccak([]byte{0x80})
}

// IsEmptyRoot reports whether a root names an empty trie.
func IsEmptyRoot(root []byte) bool {
	return EqualBytes(root, EmptyRoot())
}

// EqualBytes reports whether two byte strings are equal. Gno does not define
// equality on slices.
func EqualBytes(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// VerifyProof walks the proof of one key against a trie root and returns the
// value stored at the key.
//
// The key is the address of the value inside the trie, which for an Ethereum
// account is the Keccak-256 digest of the address and for a storage slot is the
// Keccak-256 digest of the slot word. The proof holds the RLP encodings of the
// nodes along the path, from the root down. A node shorter than 32 bytes is
// embedded in its parent and is walked in place; a longer node is referenced by
// its hash, and the next proof entry must hash to that reference.
//
// The second result reports that the key is present. A proof that reaches a
// branch without the needed child, or a leaf with a different path, proves that
// the key is absent, and that is a valid proof with a false presence flag. The
// third result reports that the proof itself is well formed and consistent with
// the root. A false third result means the caller supplied bytes that do not
// belong to this root, and the caller must reject the request.
func VerifyProof(root []byte, key []byte, proof [][]byte) (value []byte, present bool, valid bool) {
	if len(root) != 32 {
		return nil, false, false
	}
	if len(proof) == 0 {
		if IsEmptyRoot(root) {
			return nil, false, true
		}
		return nil, false, false
	}
	ns := ToNibbles(key)
	expected := root
	node := proof[0]
	next := 1
	// A node that a parent references by hash must hash to that reference. The
	// length of the node is not the test, because a parent may reference a short
	// node by hash even though a canonical trie would embed it.
	mustHash := true
	for {
		if mustHash && !EqualBytes(Keccak(node), expected) {
			return nil, false, false
		}
		it, ok := Decode(node)
		if !ok || !it.IsList {
			return nil, false, false
		}
		child, ok := stepNode(it, ns)
		if !ok {
			return nil, false, false
		}
		if child.resolved {
			return child.value, child.present, true
		}
		ns = child.nibbles
		if len(child.ref) < 32 {
			// The child is embedded in this node, so the proof carries no entry
			// for it and the walk continues with the reference itself.
			node = child.ref
			mustHash = false
			continue
		}
		if next >= len(proof) {
			return nil, false, false
		}
		expected = child.ref
		mustHash = true
		node = proof[next]
		next++
	}
}

// step is the outcome of reading one node: either the walk is finished, or it
// continues through a reference with the remaining nibbles.
type step struct {
	resolved bool
	present  bool
	value    []byte
	ref      []byte
	nibbles  []byte
}

func stepNode(it Item, ns []byte) (step, bool) {
	switch len(it.Items) {
	case 17:
		if len(ns) == 0 {
			last := it.Items[16]
			if last.IsList {
				return step{}, false
			}
			return step{resolved: true, present: len(last.Bytes) > 0, value: last.Bytes}, true
		}
		nibble := int(ns[0])
		child := it.Items[nibble]
		if !child.IsList && len(child.Bytes) == 0 {
			// An empty byte string is the absent-child marker.
			return step{resolved: true, present: false}, true
		}
		return childStep(child, ns[1:])
	case 2:
		head := it.Items[0]
		if head.IsList {
			return step{}, false
		}
		path, leaf, ok := DecodePath(head.Bytes)
		if !ok {
			return step{}, false
		}
		if len(ns) < len(path) || !hasPrefix(ns, path) {
			// The node covers a different part of the keyspace than this key.
			return step{resolved: true, present: false}, true
		}
		ns = ns[len(path):]
		if leaf {
			if len(ns) != 0 {
				return step{resolved: true, present: false}, true
			}
			last := it.Items[1]
			if last.IsList {
				return step{}, false
			}
			return step{resolved: true, present: len(last.Bytes) > 0, value: last.Bytes}, true
		}
		return childStep(it.Items[1], ns)
	}
	return step{}, false
}

// childStep preserves the two canonical child representations. An embedded
// node is an RLP list whose complete encoding is shorter than 32 bytes. A
// nonempty string reference is exactly one 32-byte hash.
func childStep(child Item, ns []byte) (step, bool) {
	if child.IsList {
		encoded := Encode(child)
		if len(encoded) >= 32 {
			return step{}, false
		}
		return step{ref: encoded, nibbles: ns}, true
	}
	if len(child.Bytes) != 32 {
		return step{}, false
	}
	return step{ref: child.Bytes, nibbles: ns}, true
}

func hasPrefix(ns, prefix []byte) bool {
	if len(ns) < len(prefix) {
		return false
	}
	for i := 0; i < len(prefix); i++ {
		if ns[i] != prefix[i] {
			return false
		}
	}
	return true
}
