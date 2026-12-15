package lamport

import "testing"

func lUnhex(s string) []byte {
	out := make([]byte, len(s)/2)
	for i := range out {
		out[i] = lHv(s[2*i])<<4 | lHv(s[2*i+1])
	}
	return out
}

func lHv(c byte) byte {
	if c >= 'a' {
		return c - 'a' + 10
	}
	return c - '0'
}

func lFlip(b []byte, i int) []byte {
	c := append([]byte(nil), b...)
	c[i] ^= 1
	return c
}

// ---- test-only signer (same format as tools/gen's Go reference) ----

func lSk(seed []byte, leaf, j int) []byte {
	in := append([]byte("coalmine/lamport/sk"), seed...)
	in = append(in, byte(leaf), byte(j>>8), byte(j))
	return sha(in)
}

func lPk(seed []byte, leaf int) []byte {
	pk := make([]byte, 0, 512*HashLen)
	for j := 0; j < 512; j++ {
		pk = append(pk, Element(lSk(seed, leaf, j))...)
	}
	return pk
}

type tSig struct {
	sig, other, pathSha, pathKec, rootSha, rootKec []byte
}

// lSign builds a tree whose leaf slots other than `leaf` are filler hashes
// (they are not real keys, which does not matter for verification), then signs msg with `leaf`.
func lSign(seed []byte, leaf int, msg []byte) tSig {
	ls := make([][]byte, Leaves)
	lk := make([][]byte, Leaves)
	for i := range ls {
		f := []byte{byte(i), 'f', 'i', 'l', 'l'}
		ls[i], lk[i] = sha(f), keccak(f)
	}
	pk := lPk(seed, leaf)
	ls[leaf] = sha(append([]byte{0}, pk...))
	lk[leaf] = keccak(append([]byte{0}, pk...))
	var out tSig
	pos := leaf
	for l := 0; l < Depth; l++ {
		out.pathSha = append(out.pathSha, ls[pos^1]...)
		out.pathKec = append(out.pathKec, lk[pos^1]...)
		ns := make([][]byte, len(ls)/2)
		nk := make([][]byte, len(ls)/2)
		for i := range ns {
			ns[i] = sha(append(append([]byte{1}, ls[2*i]...), ls[2*i+1]...))
			nk[i] = keccak(append(append([]byte{1}, lk[2*i]...), lk[2*i+1]...))
		}
		ls, lk = ns, nk
		pos >>= 1
	}
	out.rootSha, out.rootKec = ls[0], lk[0]
	d := Digest(msg)
	for i := 0; i < Bits; i++ {
		b := digestBit(d, i)
		out.sig = append(out.sig, lSk(seed, leaf, 2*i+b)...)
		out.other = append(out.other, Element(lSk(seed, leaf, 2*i+1-b))...)
	}
	return out
}

var lSeed = sha([]byte("lamport package test seed"))
var lMsg = []byte("pay 5 ugnot to g1recipient")

func TestHashPrimitives(t *testing.T) {
	// known answers: sha256("abc"), keccak256("") (legacy Keccak, not SHA3)
	if h := sha([]byte("abc")); h[0] != 0xba || h[1] != 0x78 || h[31] != 0xad {
		t.Fatal("sha256 abc")
	}
	if k := keccak(nil); k[0] != 0xc5 || k[1] != 0xd2 || k[31] != 0x70 {
		t.Fatal("keccak256 empty")
	}
}

// Cross-language: signature produced by the Go reference signer in tools/gen.
func TestGoReferenceVector(t *testing.T) {
	err := Check([]byte(lvMsg), lvLeaf, lUnhex(lvSig), lUnhex(lvOther), lUnhex(lvPathSha), lUnhex(lvPathKec), lUnhex(lvRootSha), lUnhex(lvRootKec))
	if err != nil {
		t.Fatal(err.Error())
	}
}

func TestGoReferenceVectorNegatives(t *testing.T) {
	m, sig, oth := []byte(lvMsg), lUnhex(lvSig), lUnhex(lvOther)
	ps, pk := lUnhex(lvPathSha), lUnhex(lvPathKec)
	rs, rk := lUnhex(lvRootSha), lUnhex(lvRootKec)
	if Verify([]byte("another message"), lvLeaf, sig, oth, ps, pk, rs, rk) {
		t.Fatal("accepted different message")
	}
	if Verify(m, lvLeaf+1, sig, oth, ps, pk, rs, rk) || Verify(m, lvLeaf^1, sig, oth, ps, pk, rs, rk) {
		t.Fatal("accepted wrong leaf index")
	}
	if Verify(m, lvLeaf, lFlip(sig, 100), oth, ps, pk, rs, rk) {
		t.Fatal("accepted tampered sig")
	}
	if Verify(m, lvLeaf, sig, lFlip(oth, 7000), ps, pk, rs, rk) {
		t.Fatal("accepted tampered unrevealed element")
	}
	if Verify(m, lvLeaf, sig, oth, lFlip(ps, 40), pk, rs, rk) || Verify(m, lvLeaf, sig, oth, ps, lFlip(pk, 40), rs, rk) {
		t.Fatal("accepted tampered path")
	}
	if Verify(m, lvLeaf, sig, oth, ps, pk, lFlip(rs, 0), rk) {
		t.Fatal("accepted wrong SHA root")
	}
	if Verify(m, lvLeaf, sig, oth, ps, pk, rs, lFlip(rk, 31)) {
		t.Fatal("accepted wrong Keccak root")
	}
	// roots swapped
	if Verify(m, lvLeaf, sig, oth, ps, pk, rk, rs) {
		t.Fatal("accepted swapped roots")
	}
	// the two paths swapped
	if Verify(m, lvLeaf, sig, oth, pk, ps, rs, rk) {
		t.Fatal("accepted swapped paths")
	}
}

func TestSliceWrapper(t *testing.T) {
	sig, oth := lUnhex(lvSig), lUnhex(lvOther)
	ps, pk := lUnhex(lvPathSha), lUnhex(lvPathKec)
	split := func(b []byte) [][]byte {
		var o [][]byte
		for i := 0; i < len(b); i += 32 {
			o = append(o, b[i:i+32])
		}
		return o
	}
	rs, rk := lUnhex(lvRootSha), lUnhex(lvRootKec)
	if !VerifySlices([]byte(lvMsg), lvLeaf, split(sig), split(oth), split(ps), split(pk), rs, rk) {
		t.Fatal("slice form rejected valid signature")
	}
	if VerifySlices([]byte(lvMsg), lvLeaf, split(sig)[1:], split(oth), split(ps), split(pk), rs, rk) {
		t.Fatal("slice form accepted 255 entries")
	}
	bad := split(sig)
	bad[3] = bad[3][:31]
	if VerifySlices([]byte(lvMsg), lvLeaf, bad, split(oth), split(ps), split(pk), rs, rk) {
		t.Fatal("slice form accepted a 31-byte entry")
	}
}

func TestMalformedInputsNeverPanic(t *testing.T) {
	sig, oth := lUnhex(lvSig), lUnhex(lvOther)
	ps, pk := lUnhex(lvPathSha), lUnhex(lvPathKec)
	rs, rk := lUnhex(lvRootSha), lUnhex(lvRootKec)
	m := []byte(lvMsg)
	if Verify(m, 64, sig, oth, ps, pk, rs, rk) || Verify(m, 255, sig, oth, ps, pk, rs, rk) {
		t.Fatal("accepted leaf >= 64")
	}
	if Verify(m, lvLeaf, sig[:len(sig)-1], oth, ps, pk, rs, rk) || Verify(m, lvLeaf, sig, oth[1:], ps, pk, rs, rk) {
		t.Fatal("accepted short sig/other")
	}
	if Verify(m, lvLeaf, sig, oth, ps[:191], pk, rs, rk) || Verify(m, lvLeaf, sig, oth, ps, append(pk, 0), rs, rk) {
		t.Fatal("accepted bad path length")
	}
	if Verify(m, lvLeaf, sig, oth, ps, pk, rs[:31], rk) || Verify(m, lvLeaf, sig, oth, ps, pk, rs, nil) {
		t.Fatal("accepted bad root length")
	}
	if Verify(nil, 0, nil, nil, nil, nil, nil, nil) {
		t.Fatal("accepted nil everything")
	}
}

func TestGnoSignerEveryLeafEdge(t *testing.T) {
	for _, leaf := range []int{0, 1, 63} {
		s := lSign(lSeed, leaf, lMsg)
		if err := Check(lMsg, uint8(leaf), s.sig, s.other, s.pathSha, s.pathKec, s.rootSha, s.rootKec); err != nil {
			t.Fatal("leaf " + string(rune('0'+leaf%10)) + ": " + err.Error())
		}
	}
}

func TestWrongRootOtherTree(t *testing.T) {
	a := lSign(lSeed, 5, lMsg)
	b := lSign(sha([]byte("another seed")), 5, lMsg)
	if Verify(lMsg, 5, a.sig, a.other, a.pathSha, a.pathKec, b.rootSha, a.rootKec) {
		t.Fatal("accepted wrong SHA root")
	}
	if Verify(lMsg, 5, a.sig, a.other, a.pathSha, a.pathKec, a.rootSha, b.rootKec) {
		t.Fatal("accepted wrong Keccak root")
	}
	if Verify(lMsg, 5, b.sig, b.other, b.pathSha, b.pathKec, a.rootSha, a.rootKec) {
		t.Fatal("accepted signature from another key")
	}
}

func TestWrongLeafPosition(t *testing.T) {
	s := lSign(lSeed, 5, lMsg)
	for _, l := range []uint8{0, 4, 6, 37, 63} {
		if Verify(lMsg, l, s.sig, s.other, s.pathSha, s.pathKec, s.rootSha, s.rootKec) {
			t.Fatal("accepted signature at the wrong leaf index")
		}
	}
}

func TestTamperedSignatureEveryField(t *testing.T) {
	s := lSign(lSeed, 9, lMsg)
	for _, i := range []int{0, 31, 32, 4000, 8191} {
		if Verify(lMsg, 9, lFlip(s.sig, i), s.other, s.pathSha, s.pathKec, s.rootSha, s.rootKec) {
			t.Fatal("accepted tampered sig byte")
		}
		if Verify(lMsg, 9, s.sig, lFlip(s.other, i), s.pathSha, s.pathKec, s.rootSha, s.rootKec) {
			t.Fatal("accepted tampered other byte")
		}
	}
	for _, i := range []int{0, 95, 191} {
		if Verify(lMsg, 9, s.sig, s.other, lFlip(s.pathSha, i), s.pathKec, s.rootSha, s.rootKec) {
			t.Fatal("accepted tampered sha path")
		}
		if Verify(lMsg, 9, s.sig, s.other, s.pathSha, lFlip(s.pathKec, i), s.rootSha, s.rootKec) {
			t.Fatal("accepted tampered keccak path")
		}
	}
}

func TestSignatureDoesNotCoverOtherMessage(t *testing.T) {
	s := lSign(lSeed, 11, lMsg)
	if Verify([]byte("pay 5000 ugnot to g1thief"), 11, s.sig, s.other, s.pathSha, s.pathKec, s.rootSha, s.rootKec) {
		t.Fatal("signature verified for a different message")
	}
}

// ---- gas ----

func TestGasBaselineSetup(t *testing.T) {
	_ = lUnhex(lvSig)
	_ = lUnhex(lvOther)
	_ = lUnhex(lvPathSha)
	_ = lUnhex(lvPathKec)
	_ = lUnhex(lvRootSha)
	_ = lUnhex(lvRootKec)
}

func TestGasVerify(t *testing.T) {
	if !Verify([]byte(lvMsg), lvLeaf, lUnhex(lvSig), lUnhex(lvOther), lUnhex(lvPathSha), lUnhex(lvPathKec), lUnhex(lvRootSha), lUnhex(lvRootKec)) {
		t.Fatal("verify failed")
	}
}
