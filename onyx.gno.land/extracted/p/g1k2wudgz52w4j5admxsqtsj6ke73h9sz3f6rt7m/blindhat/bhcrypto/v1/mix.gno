package bhcrypto

import (
	"crypto/sha256"
	"encoding/binary"
)

// MixRounds is the number of cut-and-choose rounds in a mix proof.
const MixRounds = 80

func applyMix(h Hat, plan mixPlan) Hat {
	g := Generator()
	cards := make([]Card, len(plan.perm))
	for k, from := range plan.perm {
		c := h.Cards[from]
		cards[k] = Card{
			C1:  Add(c.C1, Mul(g, plan.rho[k])),
			C2:  Add(c.C2, Mul(h.LockSum, plan.rho[k])),
			Tag: Mul(c.Tag, plan.s),
		}
	}
	return Hat{Base: Mul(h.Base, plan.s), LockSum: h.LockSum, Cards: cards}
}

func mixBits(ctx Context, in, out Hat, commits [][32]byte) [32]byte {
	ref := ctx.Ref()
	hin := HatHash(ref, in)
	hout := HatHash(ref, out)
	t := newTranscript("mix").ctx(ctx).bytes(hin[:]).bytes(hout[:]).u32(uint32(len(commits)))
	for _, c := range commits {
		t.bytes(c[:])
	}
	return sha256.Sum256(t.buf)
}

// VerifyMixRound checks round r of a mix proof on its own, as a flag needs.
// The challenge bits come from every commitment. opening is 0x00 | seed for a
// zero bit, or 0x01 | σ (u32 each) | δ (n scalars) | t for a one bit.
func VerifyMixRound(ctx Context, in, out Hat, commits [][32]byte, r int, opening []byte) bool {
	n := len(in.Cards)
	if len(commits) != MixRounds || r < 0 || r >= MixRounds || len(out.Cards) != n || in.LockSum != out.LockSum || len(opening) == 0 {
		return false
	}
	bits := mixBits(ctx, in, out, commits)
	bit := (bits[r>>3] >> uint(r&7)) & 1
	var rebuilt Hat
	switch {
	case opening[0] == 0 && bit == 0 && len(opening) == 1+32:
		rebuilt = applyMix(in, planFrom(opening[1:], n))
	case opening[0] == 1 && bit == 1 && len(opening) == 1+4*n+32*n+32:
		var ok bool
		if rebuilt, ok = rebuildFromOutput(out, opening[1:]); !ok {
			return false
		}
	default:
		return false
	}
	return HatHash(ctx.Ref(), rebuilt) == commits[r]
}

// rebuildFromOutput places output card k at σ_k, adding δ_k and scaling by t.
func rebuildFromOutput(out Hat, b []byte) (Hat, bool) {
	n := len(out.Cards)
	g := Generator()
	t, ok := DecodeScalar(b[36*n:])
	if !ok || t == (Scalar{}) {
		return Hat{}, false
	}
	cards := make([]Card, n)
	placed := make([]bool, n)
	for k := 0; k < n; k++ {
		m := int(binary.BigEndian.Uint32(b[4*k : 4*k+4]))
		if m < 0 || m >= n || placed[m] {
			return Hat{}, false
		}
		d, ok := DecodeScalar(b[4*n+32*k : 4*n+32*k+32])
		if !ok {
			return Hat{}, false
		}
		placed[m] = true
		c := out.Cards[k]
		cards[m] = Card{C1: Add(c.C1, Mul(g, d)), C2: Add(c.C2, Mul(out.LockSum, d)), Tag: Mul(c.Tag, t)}
	}
	return Hat{Base: Mul(out.Base, t), LockSum: out.LockSum, Cards: cards}, true
}
