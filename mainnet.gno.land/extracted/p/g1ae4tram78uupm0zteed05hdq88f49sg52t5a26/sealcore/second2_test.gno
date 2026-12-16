package sealcore

import "testing"

func TestSecondOldFindingsClosed(t *testing.T) {
	sa := newSigner("RA2", 0, 62, 63)
	sb := newSigner("RB2", 0, 63)
	a, ak := roots(sa)
	b, bk := roots(sb)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "seal")
	// leaf 63 refused for consumers
	p := signAuth(t, r, sa, tvAddr00, testConsumer, 63, "x", 140)
	mustErrHas(t, r.Authorize(tvAddr00, 63, testConsumer, "x", p, 140), "reserved", "leaf 63 for a consumer")
	// rotate A->B, then B->A refused
	rp := signAuth(t, r, sa, tvAddr00, testInstance, 63, RotatePayload(b, bk), 141)
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: rp}, 141)
	mustOK(t, err, "rotate to B")
	rp2 := signAuth(t, r, sb, tvAddr00, testInstance, 63, RotatePayload(a, ak), 142)
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: a, NewKecHex: ak, Leaf: 63, Proof: rp2}, 142)
	mustErrHas(t, err, "already used", "rotate back refused")
	// mixed: new sha, old kec also refused
	c, _ := roots(newSigner("RC2", 0))
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: c, NewKecHex: ak, Leaf: 63, Proof: rp2}, 142)
	mustErrHas(t, err, "already used", "half-old pair refused")
	// leaf 63 of B is not burned by the refused attempt: signature published, leaf unburned
	if r.LeafUsed(tvAddr00, 63) {
		t.Fatal("unexpected")
	}
	t.Log("CONFIRMED closed: leaf 63 reserved, rotate-back refused; note the refused Rotate published a leaf-63 signature without burning it")
}
