package walletset

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Property tests for the wallets tree. buildTree is an independent,
// straightforward implementation of the encoding in walletset.gno (sorted,
// deduplicated leaves; an odd last node moves up unchanged); every proof it
// produces must verify, and every tampered proof must not.

// wallets returns n distinct wallet-like strings, deliberately unsorted.
func wallets(seed string, n int) []string {
	out := make([]string, 0, n)
	for i := 0; i < n; i++ {
		sum := sha256.Sum256([]byte(seed + ":" + strconv.Itoa(i)))
		out = append(out, "g1"+hex.EncodeToString(sum[:])[:38])
	}
	return out
}

func sortedUniqueRef(in []string) []string {
	out := make([]string, 0, len(in))
	for _, w := range in {
		i := 0
		for i < len(out) && out[i] < w {
			i++
		}
		if i < len(out) && out[i] == w {
			continue
		}
		out = append(out, "")
		copy(out[i+1:], out[i:])
		out[i] = w
	}
	return out
}

// buildTree returns the root and, for each sorted leaf, its proof.
func buildTree(in []string) (string, []string, []string) {
	leaves := sortedUniqueRef(in)
	if len(leaves) == 0 {
		return EmptyRoot, nil, nil
	}
	level := make([][]byte, len(leaves))
	pos := make([]int, len(leaves)) // where each leaf's running node sits in the level
	steps := make([][]string, len(leaves))
	for i, w := range leaves {
		level[i] = LeafHash(w)
		pos[i] = i
	}
	for len(level) > 1 {
		next := make([][]byte, 0, (len(level)+1)/2)
		for i := 0; i < len(level); i += 2 {
			if i+1 == len(level) {
				next = append(next, level[i])
				continue
			}
			next = append(next, NodeHash(level[i], level[i+1]))
		}
		for k := range leaves {
			p := pos[k]
			if p%2 == 0 && p+1 < len(level) {
				steps[k] = append(steps[k], "r"+hex.EncodeToString(level[p+1]))
			} else if p%2 == 1 {
				steps[k] = append(steps[k], "l"+hex.EncodeToString(level[p-1]))
			}
			pos[k] = p / 2
		}
		level = next
	}
	proofs := make([]string, len(leaves))
	for k := range leaves {
		proofs[k] = strings.Join(steps[k], ",")
	}
	return hex.EncodeToString(level[0]), leaves, proofs
}

// Every leaf of every tree from 1 to 64 wallets is provable, odd sizes included.
func TestEveryLeafProvable1To64(t *testing.T) {
	for n := 1; n <= 64; n++ {
		root, leaves, proofs := buildTree(wallets("all", n))
		for k, w := range leaves {
			if !Verify(root, w, proofs[k]) {
				t.Fatalf("n=%d: leaf %d (%s) does not verify", n, k, w)
			}
		}
	}
}

// Input order and duplicates do not change the root: the attestor and any
// verifier get the same commitment from the same set.
func TestRootIgnoresOrderAndDuplicates(t *testing.T) {
	ws := wallets("order", 13)
	root, _, _ := buildTree(ws)
	rev := make([]string, 0, len(ws)*2)
	for i := len(ws) - 1; i >= 0; i-- {
		rev = append(rev, ws[i], ws[i])
	}
	again, leaves, _ := buildTree(rev)
	uassert.Equal(t, root, again)
	uassert.Equal(t, 13, len(leaves))
}

// With an odd count the last node moves up unchanged; it is never paired
// with a copy of itself (that would let a wallet be counted twice).
func TestOddLastNodeIsNotDuplicated(t *testing.T) {
	ws := sortedUniqueRef(wallets("odd", 3))
	a, b, c := LeafHash(ws[0]), LeafHash(ws[1]), LeafHash(ws[2])
	want := hex.EncodeToString(NodeHash(NodeHash(a, b), c))
	root, _, proofs := buildTree(ws)
	uassert.Equal(t, want, root)
	// the third wallet needs one step only
	uassert.Equal(t, 1, len(strings.Split(proofs[2], ",")))
	// the duplicating encoding gives a different root, and its proof fails here
	dup := hex.EncodeToString(NodeHash(NodeHash(a, b), NodeHash(c, c)))
	uassert.NotEqual(t, dup, root)
	uassert.False(t, Verify(root, ws[2], "r"+hex.EncodeToString(c)+",l"+hex.EncodeToString(NodeHash(a, b))))
}

// A single wallet's root is its leaf hash, proven with an empty proof.
func TestSingleWalletTree(t *testing.T) {
	root, leaves, proofs := buildTree([]string{"g1only"})
	uassert.Equal(t, hex.EncodeToString(LeafHash("g1only")), root)
	uassert.Equal(t, "", proofs[0])
	uassert.True(t, Verify(root, leaves[0], ""))
	uassert.False(t, Verify(root, "g1other", ""))
}

// Changing any single hex digit of any sibling breaks the proof.
func TestForgedSiblingRefused(t *testing.T) {
	for _, n := range []int{2, 3, 7, 16, 33} {
		root, leaves, proofs := buildTree(wallets("forge", n))
		for k, w := range leaves {
			p := []byte(proofs[k])
			// flip the last hex digit of the first sibling
			if p[64] == '0' {
				p[64] = '1'
			} else {
				p[64] = '0'
			}
			if Verify(root, w, string(p)) {
				t.Fatalf("n=%d: forged proof for leaf %d verified", n, k)
			}
		}
	}
}

// Moving a sibling to the other side ("l" <-> "r") breaks the proof.
func TestSwappedSideRefused(t *testing.T) {
	for _, n := range []int{2, 5, 9, 32} {
		root, leaves, proofs := buildTree(wallets("swap", n))
		for k, w := range leaves {
			steps := strings.Split(proofs[k], ",")
			for s := range steps {
				alt := make([]string, len(steps))
				copy(alt, steps)
				if alt[s][0] == 'l' {
					alt[s] = "r" + alt[s][1:]
				} else {
					alt[s] = "l" + alt[s][1:]
				}
				if Verify(root, w, strings.Join(alt, ",")) {
					t.Fatalf("n=%d leaf %d: step %d swapped and still verified", n, k, s)
				}
			}
		}
	}
}

// A proof belongs to one wallet: it does not prove a neighbour, and a wallet
// outside the set cannot be proven with any proof from the tree.
func TestProofIsBoundToItsWallet(t *testing.T) {
	root, leaves, proofs := buildTree(wallets("bound", 10))
	for k := range leaves {
		for j, w := range leaves {
			if j != k && Verify(root, w, proofs[k]) {
				t.Fatalf("proof of leaf %d verified leaf %d", k, j)
			}
		}
		uassert.False(t, Verify(root, "g1outsider", proofs[k]))
	}
}

// Steps applied in another order, a truncated proof or a padded one fail.
func TestProofOrderAndLengthMatter(t *testing.T) {
	root, leaves, proofs := buildTree(wallets("order2", 20))
	w, p := leaves[5], proofs[5]
	steps := strings.Split(p, ",")
	uassert.True(t, len(steps) >= 3)
	rev := make([]string, len(steps))
	for i := range steps {
		rev[len(steps)-1-i] = steps[i]
	}
	uassert.False(t, Verify(root, w, strings.Join(rev, ",")))
	uassert.False(t, Verify(root, w, strings.Join(steps[:len(steps)-1], ",")))
	uassert.False(t, Verify(root, w, p+","+steps[0]))
	uassert.False(t, Verify(root, w, p+","))
}

// Malformed steps are refused before any hashing: wrong side letter,
// uppercase or short hex, and more than 32 steps.
func TestMalformedProofRefused(t *testing.T) {
	root, leaves, proofs := buildTree(wallets("bad", 4))
	w, p := leaves[0], proofs[0]
	uassert.True(t, Verify(root, w, p))
	uassert.False(t, Verify(root, w, "x"+p[1:]))
	uassert.False(t, Verify(root, w, p[:1]+strings.ToUpper(p[1:65])+p[65:]))
	uassert.False(t, Verify(root, w, p[:64]+p[65:]))
	long := strings.TrimSuffix(strings.Repeat("r"+strings.Repeat("0", 64)+",", MaxProofSteps+1), ",")
	uassert.False(t, Verify(root, w, long))
}

// The empty set has its own root, which no wallet can be proven against.
func TestEmptyRootProvesNothing(t *testing.T) {
	root, leaves, _ := buildTree(nil)
	uassert.Equal(t, EmptyRoot, root)
	uassert.Equal(t, 0, len(leaves))
	uassert.False(t, Verify(root, "g1anyone", ""))
}


// Encoding pinned to fixed vectors, the same ones collector/test_footfall.py checks.
func TestWalletTreeVectors(t *testing.T) {
	uassert.Equal(t, "71b1043023af8251a3ba84a48c611255d25fa374df1e3418712fe201cee86dfb", EmptyRoot)
	uassert.True(t, Verify("1d07a437e1d1b41de92b13d90d5bd62aa401c686a05a039439426c2ba3460391", "g1e",
		"l90131763e6481d6c43323c34099adb01aefe89acb62a786bfe0e456014623ee5"))
	uassert.True(t, Verify("1d07a437e1d1b41de92b13d90d5bd62aa401c686a05a039439426c2ba3460391", "g1c",
		"rff62cb11548b8e1a7cfb2093d7572b949a3eaf23b8f031d3f3fe18bb11cc28a7,"+
			"lfff7822e267623f1ddb51327372939f09b7d5cde5f1f047234148aeed9a3f920,"+
			"r4d190ce5c8dccac1bae7dcfee85eaede0f0058a727647fea0a787772876b7e18"))
	// a leaf hash passed off as an inner node does not verify (domain separation)
	uassert.False(t, Verify("1d07a437e1d1b41de92b13d90d5bd62aa401c686a05a039439426c2ba3460391", "g1e", ""))
}

// Root and Proof, the builders other realms can call, agree with the
// independent buildTree above for every tree from 0 to 40 wallets.
func TestRootAndProofMatchReference(t *testing.T) {
	for n := 0; n <= 40; n++ {
		ws := wallets("builder", n)
		root, leaves, proofs := buildTree(ws)
		uassert.Equal(t, root, Root(ws))
		for k, w := range leaves {
			p, ok := Proof(ws, w)
			uassert.True(t, ok)
			uassert.Equal(t, proofs[k], p)
		}
		_, ok := Proof(ws, "g1outsider")
		uassert.False(t, ok)
	}
}

// ParseProof reads sides and siblings, and refuses what Verify refuses.
func TestParseProof(t *testing.T) {
	steps, ok := ParseProof("")
	uassert.True(t, ok)
	uassert.Equal(t, 0, len(steps))
	sib := strings.Repeat("ab", 32)
	steps, ok = ParseProof("l" + sib + ",r" + sib)
	uassert.True(t, ok)
	uassert.Equal(t, 2, len(steps))
	uassert.True(t, steps[0].Left)
	uassert.False(t, steps[1].Left)
	uassert.Equal(t, sib, hex.EncodeToString(steps[1].Sibling))
	for _, bad := range []string{"x" + sib, "l" + sib[:63], "l" + strings.ToUpper(sib), "l" + sib + ",", ","} {
		_, ok = ParseProof(bad)
		uassert.False(t, ok)
	}
}
