// The wallets Merkle tree, embedded in the realm. This file is the same code
// as the package in walletset/walletset.gno (only this header and the package
// clause differ, and scripts/test.sh checks that), kept inside the realm
// because pure packages under an address namespace (gno.land/p/g1...) are
// not served on Gno mainnet yet. AttachRoot, ProveCounted and
// ChallengeTeamWallet use it, and collector/footfall.py implements the same
// encoding in Python.
//
// Encoding:
//   - leaves are the wallet addresses, deduplicated and sorted as strings;
//   - leaf = SHA-256(0x00 || address as UTF-8);
//   - node = SHA-256(0x01 || left || right), so a node never passes as a leaf;
//   - each level pairs nodes left to right; an odd last node moves up
//     unchanged and is never paired with itself;
//   - the root of an empty set is SHA-256("footfall-wallets-v1:empty");
//   - a proof lists the siblings from the leaf up, comma-separated, each one
//     "l" or "r" (the side the sibling sits on) followed by 64 lowercase hex
//     characters; at most MaxProofSteps steps.
package footfall

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// MaxProofSteps bounds a proof: a tree of up to 2^32 wallets.
const MaxProofSteps = 32

// EmptyRoot is the root of the empty set.
var EmptyRoot = sumHex([]byte("footfall-wallets-v1:empty"))

// Step is one level of a proof: the sibling hash and the side it sits on.
type Step struct {
	Left    bool // the sibling is on the left: node = NodeHash(Sibling, running)
	Sibling []byte
}

// LeafHash returns SHA-256(0x00 || wallet).
func LeafHash(wallet string) []byte {
	b := make([]byte, 0, len(wallet)+1)
	b = append(b, 0)
	b = append(b, wallet...)
	sum := sha256.Sum256(b)
	return sum[:]
}

// NodeHash returns SHA-256(0x01 || left || right).
func NodeHash(left, right []byte) []byte {
	b := make([]byte, 0, len(left)+len(right)+1)
	b = append(b, 1)
	b = append(b, left...)
	b = append(b, right...)
	sum := sha256.Sum256(b)
	return sum[:]
}

// ParseProof splits a proof string into steps. It returns false for a
// malformed proof: a step that is not "l" or "r" plus 64 lowercase hex
// characters, an empty step, or more than MaxProofSteps steps. The empty
// string is a valid proof with no steps (a one-wallet tree).
func ParseProof(proof string) ([]Step, bool) {
	if proof == "" {
		return nil, true
	}
	parts := strings.Split(proof, ",")
	if len(parts) > MaxProofSteps {
		return nil, false
	}
	steps := make([]Step, 0, len(parts))
	for _, st := range parts {
		if len(st) != 65 || (st[0] != 'l' && st[0] != 'r') || !ValidHash(st[1:]) {
			return nil, false
		}
		sib, err := hex.DecodeString(st[1:])
		if err != nil {
			return nil, false
		}
		steps = append(steps, Step{Left: st[0] == 'l', Sibling: sib})
	}
	return steps, true
}

// Verify reports whether proof shows that wallet is in the set whose root is
// root. A malformed proof is false, never a panic.
func Verify(root, wallet, proof string) bool {
	steps, ok := ParseProof(proof)
	if !ok {
		return false
	}
	h := LeafHash(wallet)
	for _, s := range steps {
		if s.Left {
			h = NodeHash(s.Sibling, h)
		} else {
			h = NodeHash(h, s.Sibling)
		}
	}
	return hex.EncodeToString(h) == root
}

// Root returns the root of a set of wallets, in any order, duplicates allowed.
func Root(wallets []string) string {
	root, _ := build(wallets, "")
	return root
}

// Proof returns the proof of wallet in the set, and false if the wallet is
// not in it.
func Proof(wallets []string, wallet string) (string, bool) {
	_, proof := build(wallets, wallet)
	if proof == nil {
		return "", false
	}
	return strings.Join(proof, ","), true
}

// build returns the root and, when target is one of the wallets, its proof
// steps (non-nil, possibly empty).
func build(wallets []string, target string) (string, []string) {
	leaves := sortedUnique(wallets)
	if len(leaves) == 0 {
		return EmptyRoot, nil
	}
	pos := -1
	level := make([][]byte, len(leaves))
	for i, w := range leaves {
		level[i] = LeafHash(w)
		if w == target {
			pos = i
		}
	}
	var proof []string
	if pos >= 0 {
		proof = []string{}
	}
	for len(level) > 1 {
		if pos >= 0 {
			if pos%2 == 0 && pos+1 < len(level) {
				proof = append(proof, "r"+hex.EncodeToString(level[pos+1]))
			} else if pos%2 == 1 {
				proof = append(proof, "l"+hex.EncodeToString(level[pos-1]))
			}
			pos /= 2
		}
		next := make([][]byte, 0, (len(level)+1)/2)
		for i := 0; i < len(level); i += 2 {
			if i+1 == len(level) {
				next = append(next, level[i])
				continue
			}
			next = append(next, NodeHash(level[i], level[i+1]))
		}
		level = next
	}
	return hex.EncodeToString(level[0]), proof
}

// sortedUnique returns the wallets sorted as strings, without duplicates.
func sortedUnique(in []string) []string {
	out := make([]string, 0, len(in))
	for _, w := range in {
		lo, hi := 0, len(out)
		for lo < hi {
			m := (lo + hi) / 2
			if out[m] < w {
				lo = m + 1
			} else {
				hi = m
			}
		}
		if lo < len(out) && out[lo] == w {
			continue
		}
		out = append(out, "")
		copy(out[lo+1:], out[lo:])
		out[lo] = w
	}
	return out
}

// ValidHash reports whether h is 64 lowercase hex characters.
func ValidHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func sumHex(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}
