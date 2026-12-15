package bip32proof

import "testing"

func tUnhex(s string) []byte {
	out := make([]byte, len(s)/2)
	for i := range out {
		out[i] = tHv(s[2*i])<<4 | tHv(s[2*i+1])
	}
	return out
}

func tHv(c byte) byte {
	if c >= 'a' {
		return c - 'a' + 10
	}
	return c - '0'
}

func tHex(b []byte) string {
	const d = "0123456789abcdef"
	o := make([]byte, 0, 2*len(b))
	for _, x := range b {
		o = append(o, d[x>>4], d[x&15])
	}
	return string(o)
}

func tFlip(b []byte, i int) []byte {
	c := append([]byte(nil), b...)
	c[i] ^= 1
	return c
}

// gnokey-confirmed (probe5: `gnokey add --recover` with the public test mnemonic, index 0 and 1).
const gnokeyAddr0 = "g19rl4cm2hmr8afy4kldpxz3fka4jguq0a0u3773"
const gnokeyAddr1 = "g1jrkmdcwgq94uaamx6zax2luewlhf7u4k0y6jhx"
const gnokeyGpub1 = "gpub1pgfj7ard9eg82cjtv4u4xetrwqer2dntxyfzxz3pqw56qamp2lcaac0794jk9p68qkdg09k7ngme7vq4cnw0fqlkfpq2v5axqeq"

// ---------------- hashes ----------------

func TestSHA512Vectors(t *testing.T) {
	for _, v := range shaVecs {
		d := Sum512(tUnhex(v.msg))
		if tHex(d[:]) != v.want {
			t.Fatal("sha512 mismatch: " + v.desc)
		}
	}
}

func TestHMACSHA512RFC4231(t *testing.T) {
	for _, v := range hmacVecs {
		h := HmacSHA512(tUnhex(v.key), tUnhex(v.data))
		if tHex(h[:]) != v.want {
			t.Fatal("hmac mismatch: " + v.name)
		}
	}
}

// ---------------- BIP-32 official vectors 1 and 2: public derivation ----------------

func TestBIP32PublicDerivationVectors(t *testing.T) {
	if len(bipVecs) != 6 {
		t.Fatal("expected 6 public derivation steps (3 per official vector)")
	}
	for _, v := range bipVecs {
		pub, ch, err := CKDpub(tUnhex(v.parentPub), tUnhex(v.parentChain), v.index)
		if err != nil {
			t.Fatal(v.name + ": " + err.Error())
		}
		if tHex(pub) != v.childPub {
			t.Fatal(v.name + ": child pubkey mismatch " + tHex(pub))
		}
		if tHex(ch) != v.childChain {
			t.Fatal(v.name + ": child chain code mismatch " + tHex(ch))
		}
	}
}

func TestCKDpubRejectsBadInput(t *testing.T) {
	v := bipVecs[0]
	pp, pc := tUnhex(v.parentPub), tUnhex(v.parentChain)
	if _, _, err := CKDpub(pp, pc, 0x80000000); err == nil {
		t.Fatal("hardened index accepted")
	}
	if _, _, err := CKDpub(pp, pc[:31], 1); err == nil {
		t.Fatal("short chain accepted")
	}
	if _, _, err := CKDpub(pp[:32], pc, 1); err == nil {
		t.Fatal("short pubkey accepted")
	}
	if _, _, err := CKDpub(nil, nil, 1); err == nil {
		t.Fatal("nil accepted")
	}
}

// ---------------- gnokey-matched address vectors ----------------

func TestAddressFromPubAndGnokey(t *testing.T) {
	if gnokeyAddr0 != addrVecs[0].addr || gnokeyAddr1 != addrVecs[1].addr {
		t.Fatal("generator addresses differ from gnokey-confirmed literals")
	}
	g, err := Gpub(tUnhex(addrVecs[1].pub))
	if err != nil || g != gnokeyGpub1 {
		t.Fatal("gpub mismatch vs gnokey: " + g)
	}
	for _, v := range addrVecs {
		if AddressFromPub(tUnhex(v.pub)) != address(v.addr) {
			t.Fatal("AddressFromPub mismatch " + v.addr)
		}
	}
	if AddressFromPub(nil) != "" || AddressFromPub(make([]byte, 33)) != "" || AddressFromPub(tUnhex(addrVecs[0].pub)[:32]) != "" {
		t.Fatal("bad pubkey must give empty address")
	}
	bad := tUnhex(addrVecs[0].pub)
	bad[0] = 4
	if AddressFromPub(bad) != "" {
		t.Fatal("bad prefix must give empty address")
	}
}

// ---------------- VerifyXpub ----------------

func xpubFor(acct uint32) ([]byte, []byte) {
	switch acct {
	case 0:
		return tUnhex(acct0Pub), tUnhex(acct0Chain)
	case 1:
		return tUnhex(acct1Pub), tUnhex(acct1Chain)
	}
	return tUnhex(acct7Pub), tUnhex(acct7Chain)
}

func TestVerifyXpubIdx0(t *testing.T) { // gnokey-matched
	p, c := xpubFor(0)
	if err := VerifyXpub(p, c, 0, address(gnokeyAddr0)); err != nil {
		t.Fatal(err.Error())
	}
}

func TestVerifyXpubIdx1(t *testing.T) { // gnokey-matched
	p, c := xpubFor(0)
	if err := VerifyXpub(p, c, 1, address(gnokeyAddr1)); err != nil {
		t.Fatal(err.Error())
	}
}

func TestVerifyXpubOtherVectors(t *testing.T) {
	for _, v := range addrVecs {
		if v.acct == 0 && v.idx <= 1 {
			continue
		}
		p, c := xpubFor(v.acct)
		if err := VerifyXpub(p, c, v.idx, address(v.addr)); err != nil {
			t.Fatal("acct/idx " + v.addr + ": " + err.Error())
		}
	}
}

func TestVerifyXpubNegatives(t *testing.T) {
	p, c := xpubFor(0)
	a0, a1 := address(addrVecs[0].addr), address(addrVecs[1].addr)
	if VerifyXpub(p, c, 1, a0) == nil {
		t.Fatal("accepted wrong address for index")
	}
	if VerifyXpub(p, c, 0, a1) == nil {
		t.Fatal("accepted wrong address")
	}
	if VerifyXpub(p, c, 0, "") == nil {
		t.Fatal("accepted empty address")
	}
	p1, c1 := xpubFor(1)
	if VerifyXpub(p1, c1, 0, a0) == nil {
		t.Fatal("accepted other account's xpub")
	}
	if VerifyXpub(p, tFlip(c, 31), 0, a0) == nil {
		t.Fatal("accepted tweaked chain code")
	}
	if VerifyXpub(tFlip(p, 5), c, 0, a0) == nil {
		t.Fatal("accepted tweaked pubkey (off curve or wrong)")
	}
}

func TestVerifyXpubMalformed(t *testing.T) {
	p, c := xpubFor(0)
	a0 := address(addrVecs[0].addr)
	if VerifyXpub(p, c, 0x80000000, a0) == nil {
		t.Fatal("accepted hardened index")
	}
	if VerifyXpub(p, c[:31], 0, a0) == nil || VerifyXpub(p, append(c, 0), 0, a0) == nil {
		t.Fatal("accepted bad chain length")
	}
	if VerifyXpub(p[:32], c, 0, a0) == nil || VerifyXpub(nil, nil, 0, a0) == nil {
		t.Fatal("accepted bad pubkey length")
	}
	bp := append([]byte(nil), p...)
	bp[0] = 4
	if VerifyXpub(bp, c, 0, a0) == nil {
		t.Fatal("accepted bad prefix")
	}
	// x >= p
	ff := make([]byte, 33)
	ff[0] = 2
	for i := 1; i < 33; i++ {
		ff[i] = 0xff
	}
	if VerifyXpub(ff, c, 0, a0) == nil {
		t.Fatal("accepted x >= p")
	}
	// x with no square root on the curve: find one by scanning
	for x := byte(1); x < 100; x++ {
		cand := make([]byte, 33)
		cand[0], cand[32] = 2, x
		if _, ok := decompress(cand); !ok {
			if VerifyXpub(cand, c, 0, a0) == nil {
				t.Fatal("accepted off-curve x")
			}
			return
		}
	}
	t.Fatal("no off-curve x found in scan")
}

// ---------------- VerifyAncestor / AccountXpubFromAncestor ----------------

func TestAccountXpubFromAncestor(t *testing.T) {
	k, c := tUnhex(kCoinHex), tUnhex(cCoinHex)
	for _, a := range []uint32{0, 1, 7} {
		pub, ch, err := AccountXpubFromAncestor(k, c, a)
		if err != nil {
			t.Fatal(err.Error())
		}
		wp, wc := xpubFor(a)
		if tHex(pub) != tHex(wp) || tHex(ch) != tHex(wc) {
			t.Fatal("account xpub mismatch")
		}
	}
}

func TestVerifyAncestorIdx0(t *testing.T) {
	if err := VerifyAncestor(tUnhex(kCoinHex), tUnhex(cCoinHex), 0, 0, address(gnokeyAddr0)); err != nil {
		t.Fatal(err.Error())
	}
}

func TestVerifyAncestorIdx1(t *testing.T) {
	if err := VerifyAncestor(tUnhex(kCoinHex), tUnhex(cCoinHex), 0, 1, address(gnokeyAddr1)); err != nil {
		t.Fatal(err.Error())
	}
}

func TestVerifyAncestorAcct1(t *testing.T) {
	for _, v := range addrVecs {
		if v.acct != 1 {
			continue
		}
		if err := VerifyAncestor(tUnhex(kCoinHex), tUnhex(cCoinHex), 1, v.idx, address(v.addr)); err != nil {
			t.Fatal(err.Error())
		}
	}
}

func TestAncestorNegatives(t *testing.T) {
	k, c := tUnhex(kCoinHex), tUnhex(cCoinHex)
	a0, a1 := address(addrVecs[0].addr), address(addrVecs[1].addr)
	if VerifyAncestor(k, c, 1, 0, a0) == nil {
		t.Fatal("accepted wrong account")
	}
	if VerifyAncestor(k, c, 0, 1, a0) == nil {
		t.Fatal("accepted wrong index")
	}
	if VerifyAncestor(k, c, 0, 0, a1) == nil {
		t.Fatal("accepted wrong addr")
	}
	if VerifyAncestor(k, tFlip(c, 31), 0, 0, a0) == nil {
		t.Fatal("accepted tweaked chain code")
	}
	if VerifyAncestor(tFlip(k, 31), c, 0, 0, a0) == nil {
		t.Fatal("accepted tweaked k")
	}
}

func TestAncestorMalformed(t *testing.T) {
	k, c := tUnhex(kCoinHex), tUnhex(cCoinHex)
	a0 := address(addrVecs[0].addr)
	if VerifyAncestor(make([]byte, 32), c, 0, 0, a0) == nil {
		t.Fatal("accepted k = 0")
	}
	if VerifyAncestor(feBytes(fn), c, 0, 0, a0) == nil {
		t.Fatal("accepted k = n")
	}
	ff := make([]byte, 32)
	for i := range ff {
		ff[i] = 0xff
	}
	if VerifyAncestor(ff, c, 0, 0, a0) == nil {
		t.Fatal("accepted k = 2^256-1")
	}
	if VerifyAncestor(k, c, 0x80000000, 0, a0) == nil {
		t.Fatal("accepted hardened account")
	}
	if VerifyAncestor(k, c, 0, 0x80000000, a0) == nil {
		t.Fatal("accepted hardened index")
	}
	if VerifyAncestor(k[:31], c, 0, 0, a0) == nil || VerifyAncestor(k, c[:31], 0, 0, a0) == nil || VerifyAncestor(nil, nil, 0, 0, a0) == nil {
		t.Fatal("accepted bad lengths")
	}
	if _, _, err := AccountXpubFromAncestor(k, c, 0x80000000); err == nil {
		t.Fatal("AccountXpubFromAncestor accepted hardened account")
	}
	if _, _, err := AccountXpubFromAncestor(nil, nil, 0); err == nil {
		t.Fatal("AccountXpubFromAncestor accepted nil")
	}
}

// ---------------- scalar multiplication consistency ----------------

func TestMulPointMatchesWindowTable(t *testing.T) {
	g := gEntry(0)
	nm1 := fn
	nm1[0]--
	for _, k := range []fe{feFromBytes(tUnhex(kCoinHex)), {1}, {2}, {16}, nm1} {
		a, b := mulGW(k), mulPoint(k, g)
		if a != b || a.inf {
			t.Fatal("mulPoint != mulGW")
		}
	}
	if !mulGW(fe{}).inf || !mulPoint(fe{}, g).inf {
		t.Fatal("0*G must be infinity")
	}
	m := mulGW(nm1)
	if m.x != g.x || m.y != feSub(fe{}, g.y) {
		t.Fatal("(n-1)G != -G")
	}
	if !affAdd(m, g).inf {
		t.Fatal("-G + G != infinity")
	}
}

// ---------------- ECDSA ----------------

func TestECDSAVerifyValid(t *testing.T) {
	for i, v := range ecVecs {
		if !VerifyECDSA(tUnhex(v.pub), tUnhex(v.hash), tUnhex(v.sig)) {
			t.Fatal("valid low-S signature rejected, vector " + string(rune('0'+i)))
		}
	}
}

func TestECDSAHighSAccepted(t *testing.T) {
	v := ecVecs[0]
	if !VerifyECDSA(tUnhex(v.pub), tUnhex(v.hash), tUnhex(v.sigHighS)) {
		t.Fatal("high-S variant rejected (low-S is not required)")
	}
}

func TestECDSATampered(t *testing.T) {
	v := ecVecs[1]
	pub, h, sig := tUnhex(v.pub), tUnhex(v.hash), tUnhex(v.sig)
	if VerifyECDSA(pub, tFlip(h, 0), sig) || VerifyECDSA(pub, tFlip(h, 31), sig) {
		t.Fatal("accepted tampered hash")
	}
	if VerifyECDSA(pub, h, tFlip(sig, 0)) || VerifyECDSA(pub, h, tFlip(sig, 31)) {
		t.Fatal("accepted tampered r")
	}
	if VerifyECDSA(pub, h, tFlip(sig, 32)) || VerifyECDSA(pub, h, tFlip(sig, 63)) {
		t.Fatal("accepted tampered s")
	}
	other := tUnhex(ecVecs[2].pub)
	if VerifyECDSA(other, h, sig) {
		t.Fatal("accepted wrong public key")
	}
	if VerifyECDSA(tFlip(pub, 7), h, sig) {
		t.Fatal("accepted tampered public key")
	}
	// swapped r and s
	sw := append(append([]byte(nil), sig[32:]...), sig[:32]...)
	if VerifyECDSA(pub, h, sw) {
		t.Fatal("accepted swapped r,s")
	}
	// signature of another message
	if VerifyECDSA(pub, tUnhex(ecVecs[3].hash), sig) {
		t.Fatal("accepted signature for another message")
	}
}

func TestECDSAMalformed(t *testing.T) {
	v := ecVecs[0]
	pub, h, sig := tUnhex(v.pub), tUnhex(v.hash), tUnhex(v.sig)
	z := make([]byte, 32)
	ff := make([]byte, 32)
	for i := range ff {
		ff[i] = 0xff
	}
	join := func(a, b []byte) []byte { return append(append([]byte(nil), a...), b...) }
	if VerifyECDSA(pub, h, join(z, sig[32:])) {
		t.Fatal("accepted r = 0")
	}
	if VerifyECDSA(pub, h, join(sig[:32], z)) {
		t.Fatal("accepted s = 0")
	}
	if VerifyECDSA(pub, h, join(feBytes(fn), sig[32:])) {
		t.Fatal("accepted r = n")
	}
	if VerifyECDSA(pub, h, join(sig[:32], feBytes(fn))) {
		t.Fatal("accepted s = n")
	}
	if VerifyECDSA(pub, h, join(ff, ff)) {
		t.Fatal("accepted r,s = 2^256-1")
	}
	if VerifyECDSA(pub, h, sig[:63]) || VerifyECDSA(pub, h, append(append([]byte(nil), sig...), 0)) || VerifyECDSA(pub, h, nil) {
		t.Fatal("accepted bad sig length")
	}
	if VerifyECDSA(pub, h[:31], sig) || VerifyECDSA(pub, nil, sig) {
		t.Fatal("accepted bad hash length")
	}
	if VerifyECDSA(pub[:32], h, sig) || VerifyECDSA(nil, h, sig) {
		t.Fatal("accepted bad pubkey length")
	}
	bp := append([]byte(nil), pub...)
	bp[0] = 4
	if VerifyECDSA(bp, h, sig) {
		t.Fatal("accepted bad pubkey prefix")
	}
	bp[0] = 2
	copy(bp[1:], ff) // x >= p
	if VerifyECDSA(bp, h, sig) {
		t.Fatal("accepted x >= p")
	}
}

// hash >= n is reduced mod n (2^256-1 and n+1 behave like 2^256-1-n and 1).
func TestECDSAHashReduction(t *testing.T) {
	v := ecVecs[0]
	pub, sig := tUnhex(v.pub), tUnhex(v.sig)
	ff := make([]byte, 32)
	for i := range ff {
		ff[i] = 0xff
	}
	if VerifyECDSA(pub, ff, sig) {
		t.Fatal("random signature must not verify for the all-ff hash")
	}
}

// ---------------- gas measurements (run with -v) ----------------

func TestGasHmacSha512(t *testing.T) {
	_ = HmacSHA512(tUnhex(cCoinHex), make([]byte, 37))
}

func TestGasMulGW(t *testing.T) {
	_ = mulGW(feFromBytes(tUnhex(kCoinHex)))
}

func TestGasMulPoint(t *testing.T) {
	g := gEntry(0)
	_ = mulPoint(feFromBytes(tUnhex(kCoinHex)), g)
}

func TestGasBaselineHex(t *testing.T) {
	v := ecVecs[0]
	_ = tUnhex(v.pub)
	_ = tUnhex(v.hash)
	_ = tUnhex(v.sig)
}

func TestGasVerifyECDSA(t *testing.T) {
	v := ecVecs[0]
	if !VerifyECDSA(tUnhex(v.pub), tUnhex(v.hash), tUnhex(v.sig)) {
		t.Fatal("verify failed")
	}
}

func TestGasVerifyXpub(t *testing.T) {
	p, c := xpubFor(0)
	if VerifyXpub(p, c, 1, address(gnokeyAddr1)) != nil {
		t.Fatal("verify failed")
	}
}

func TestGasVerifyAncestor(t *testing.T) {
	if VerifyAncestor(tUnhex(kCoinHex), tUnhex(cCoinHex), 0, 1, address(gnokeyAddr1)) != nil {
		t.Fatal("verify failed")
	}
}

func TestGasAccountXpub(t *testing.T) {
	if _, _, err := AccountXpubFromAncestor(tUnhex(kCoinHex), tUnhex(cCoinHex), 0); err != nil {
		t.Fatal("failed")
	}
}

func TestGasBaselineSetup(t *testing.T) {
	_ = tUnhex(kCoinHex)
	_ = tUnhex(cCoinHex)
}

// Every compact table entry equals the expected multiple: entry(j,d) = entry(j,d-1)+entry(j,1)
// and entry(j+1,1) = 16*entry(j,1). Entry 0 must be the standard generator G.
func TestGTableEntries(t *testing.T) {
	g := gEntry(0)
	if g.x != (fe{0x59f2815b16f81798, 0x29bfcdb2dce28d9, 0x55a06295ce870b07, 0x79be667ef9dcbbac}) ||
		g.y != (fe{0x9c47d08ffb10d4b8, 0xfd17b448a6855419, 0x5da4fbfc0e1108a8, 0x483ada7726a3c465}) {
		t.Fatal("entry 0 is not G")
	}
	base := g
	for j := 0; j <= 64; j++ {
		acc := base
		for d := 1; d <= 8; d++ {
			if gEntry(8*j+d-1) != acc {
				t.Fatalf("table entry j=%d d=%d wrong", j, d)
			}
			acc = affAdd(acc, base)
		}
		for i := 0; i < 4; i++ {
			base = affAdd(base, base)
		}
	}
}

func TestMulGWSignedDigitEdges(t *testing.T) {
	g := gEntry(0)
	for _, k := range []fe{{8}, {9}, {15}, {0x88}, {0xff}, {0, 0, 0, 0xffffffffffffffff}, {0x9999999999999999, 0x9999999999999999, 0x9999999999999999, 0x9999999999999999}} {
		if mulGW(k) != mulPoint(k, g) {
			t.Fatalf("mulGW != mulPoint for %x", k)
		}
	}
}
