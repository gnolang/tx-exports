// Package zkprivacy is Parley's privacy rule made with zero-knowledge proofs.
// With it, a request's limit and every offer that does not win stay sealed
// for good.
//
// What is sealed, and how:
//
//	sealed limit  Poseidon(limit, salt), posted by the owner
//	owner key     a Baby Jubjub public key, posted by the owner
//	sealed offer  Poseidon(amount, salt), sent by a filler
//	locked copy   the offer's amount and salt, locked to the owner key
//	              (ElGamal-style: R = r*G, shared = r*(8*ownerKey),
//	              and the two values each have a hash of shared added)
//
// What this realm checks, as the three parts of a Parley privacy rule:
//
//   - CheckPost: the sealed limit is a field element, and the owner key is a
//     real point on the curve and not a weak one. Without this, a request
//     could be posted with a key nothing can be locked to, and every filler
//     would lose their deposit for not handing over.
//   - CheckHandOver: a Groth16 proof that the locked copy holds exactly the
//     amount and salt behind the filler's sealed offer, locked to this
//     owner's key, with an amount from 1 to 2^62 - 1.
//   - CheckClose: one Groth16 proof, from the owner, of which sealed offer
//     is best and whether it meets the sealed limit. It shows the winner and
//     its amount when there is a deal, and nothing when there is not.
//
// This realm holds the two circuits' verifying keys. It keeps no other state
// and holds no coins.
//
// Trust. The keys were made by a one-machine setup, which is fine for a
// testnet and not for real funds: whoever ran the setup could forge proofs.
// A launch with real funds needs a setup run by several independent people.
package zkprivacy

import (
	"crypto/bn254"
	"encoding/hex"
	"strings"

	"gno.land/p/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleytest/parley/groth16"
	"gno.land/r/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleytest/parley"
)

const (
	fieldSize = groth16.FieldSize
	// proofSize is A (G1) + B (G2) + C (G1), in bytes.
	proofSize = groth16.G1Size + groth16.G2Size + groth16.G1Size
	// keySize is an owner key: x | y.
	keySize = 2 * fieldSize
	// lockedSize is a locked copy: R x | R y | locked amount | locked salt.
	lockedSize = 4 * fieldSize

	// The Baby Jubjub curve is a*x^2 + y^2 = 1 + d*x^2*y^2.
	curveA = 168700
	curveD = 168696
)

var (
	offerKey groth16.VerifyingKey
	closeKey groth16.VerifyingKey
)

func init(cur realm) {
	offerKey = buildKey(offerAlpha, offerBeta, offerGamma, offerDelta, offerIC)
	closeKey = buildKey(closeAlpha, closeBeta, closeGamma, closeDelta, closeIC)
	// Check every point of both keys once, here, so a bad key can never be
	// installed. The closing proof has six public values and then one seal
	// for each offer slot Parley asks about.
	if !offerKey.Valid() || offerKey.NumInputs() != 8 {
		panic("zkprivacy: bad sealed-offer key")
	}
	if !closeKey.Valid() || closeKey.NumInputs() != 6+parley.MaxOffers {
		panic("zkprivacy: bad best-offer key")
	}
	if len(weakKeys) != 8 {
		panic("zkprivacy: bad weak-key list")
	}
	parley.RegisterPrivacyRule(cross(cur), CheckPost, CheckHandOver, CheckClose)
}

func buildKey(alpha, beta, gamma, delta string, ic []string) groth16.VerifyingKey {
	vk := groth16.VerifyingKey{
		Alpha: mustHex(alpha),
		Beta:  mustHex(beta),
		Gamma: mustHex(gamma),
		Delta: mustHex(delta),
	}
	for _, p := range ic {
		vk.IC = append(vk.IC, mustHex(p))
	}
	return vk
}

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("zkprivacy: bad hex in key")
	}
	return b
}

// field returns n as a 32-byte big-endian number.
func field(n uint64) []byte {
	b := make([]byte, fieldSize)
	for i := 0; i < 8; i++ {
		b[fieldSize-1-i] = byte(n >> (8 * uint(i)))
	}
	return b
}

// fromHex decodes s if it is exactly size bytes of lowercase hex. Uppercase
// is refused so that every value has one spelling only; the weak-key list,
// for one, is compared as text.
func fromHex(s string, size int) ([]byte, bool) {
	if len(s) != 2*size {
		return nil, false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return nil, false
		}
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, false
	}
	return b, true
}

// fields decodes s as count field elements, each 32 bytes and below the
// field size.
func fields(s string, count int) ([][]byte, bool) {
	b, ok := fromHex(s, count*fieldSize)
	if !ok {
		return nil, false
	}
	out := make([][]byte, count)
	for i := 0; i < count; i++ {
		out[i] = b[i*fieldSize : (i+1)*fieldSize]
		if !groth16.InField(out[i]) {
			return nil, false
		}
	}
	return out, true
}

func splitProof(s string) (groth16.Proof, bool) {
	b, ok := fromHex(s, proofSize)
	if !ok {
		return groth16.Proof{}, false
	}
	return groth16.Proof{
		A: b[:groth16.G1Size],
		B: b[groth16.G1Size : groth16.G1Size+groth16.G2Size],
		C: b[groth16.G1Size+groth16.G2Size:],
	}, true
}

func validDirection(d int) bool {
	return d == parley.Paying || d == parley.Receiving
}

// CheckPost reports whether a request's sealed limit and owner key are well
// made. Anything malformed answers false; it never panics.
func CheckPost(q parley.PostQuery) bool {
	if !validDirection(q.Direction) {
		return false
	}
	if _, ok := fields(q.Sealed, 1); !ok {
		return false
	}
	return GoodOwnerKey(q.OwnerKey)
}

// GoodOwnerKey reports whether key, as x|y in hex, can safely have offers
// locked to it: both numbers are field elements, the point is on the Baby
// Jubjub curve, and it is not one of the 8 weak points.
//
// These are exactly the conditions the sealed-offer circuit puts on the
// owner key. A key that passes here is one every filler can make a
// hand-over proof for.
func GoodOwnerKey(key string) bool {
	xy, ok := fields(key, 2)
	if !ok {
		return false
	}
	for _, w := range weakKeys {
		if key == w {
			return false
		}
	}
	return onCurve(xy[0], xy[1])
}

// onCurve reports whether a*x^2 + y^2 == 1 + d*x^2*y^2 in the field.
//
// Gno has no big-number arithmetic for this field, but it does have the
// BN254 curve, whose group of points has exactly this field's size. So the
// sum is worked out "in the exponent": for the curve's base point G, the
// point u*G equals v*G exactly when u == v in the field. Each
// multiplication below is by a number that is known (x, y, a or d), which
// is all this needs.
func onCurve(x, y []byte) bool {
	g := make([]byte, groth16.G1Size)
	g[fieldSize-1] = 1   // x = 1
	g[2*fieldSize-1] = 2 // y = 2

	x2, ok := mulTwice(g, x) // x^2 * G
	if !ok {
		return false
	}
	y2, ok := mulTwice(g, y) // y^2 * G
	if !ok {
		return false
	}
	x2y2, ok := mulTwice(x2, y) // x^2 * y^2 * G
	if !ok {
		return false
	}
	ax2, ok := g1Mul(x2, field(curveA))
	if !ok {
		return false
	}
	dx2y2, ok := g1Mul(x2y2, field(curveD))
	if !ok {
		return false
	}
	left, ok := g1Add(ax2, y2)
	if !ok {
		return false
	}
	right, ok := g1Add(g, dx2y2)
	if !ok {
		return false
	}
	return string(left) == string(right)
}

func mulTwice(p, scalar []byte) ([]byte, bool) {
	once, ok := g1Mul(p, scalar)
	if !ok {
		return nil, false
	}
	return g1Mul(once, scalar)
}

// g1Add and g1Mul wrap Gno's curve functions. Those report failure with an
// EMPTY slice, not nil, so the result's length is what is checked.
func g1Add(p, q []byte) ([]byte, bool) {
	in := make([]byte, 0, 2*groth16.G1Size)
	in = append(in, p...)
	in = append(in, q...)
	out := bn254.G1Add(in)
	return out, len(out) == groth16.G1Size
}

func g1Mul(p, scalar []byte) ([]byte, bool) {
	in := make([]byte, 0, groth16.G1Size+fieldSize)
	in = append(in, p...)
	in = append(in, scalar...)
	out := bn254.G1Mul(in)
	return out, len(out) == groth16.G1Size
}

// CheckHandOver reports whether q.Proof proves that q.Locked holds exactly
// the amount and salt behind q.Seal, locked so that the holder of
// q.OwnerKey can read them. Anything malformed answers false; it never
// panics.
//
// The proof's public values are, in order: the seal, the owner key (x, y),
// the locked copy (R x, R y, locked amount, locked salt) and the context.
func CheckHandOver(q parley.HandOverQuery) bool {
	seal, ok := fields(q.Seal, 1)
	if !ok {
		return false
	}
	key, ok := fields(q.OwnerKey, 2)
	if !ok {
		return false
	}
	locked, ok := fields(q.Locked, 4)
	if !ok {
		return false
	}
	context, ok := fields(q.Context, 1)
	if !ok {
		return false
	}
	proof, ok := splitProof(q.Proof)
	if !ok {
		return false
	}
	inputs := [][]byte{seal[0], key[0], key[1], locked[0], locked[1], locked[2], locked[3], context[0]}
	return groth16.Verify(offerKey, proof, inputs)
}

// CheckClose reports whether q.Proof proves the owner's claim in q about
// the sealed offers in q.Seals. Anything malformed answers false; it never
// panics.
//
// The proof's public values are, in order: meets, winner, amount, the
// sealed limit, the direction, the context, and then one seal for each
// offer slot, with zero for an empty slot.
func CheckClose(q parley.CloseQuery) bool {
	if !validDirection(q.Direction) {
		return false
	}
	if q.Winner < 0 || q.Winner >= parley.MaxOffers || q.Amount < 0 {
		return false
	}
	// With no deal the proof shows a winner and amount of zero. Refusing
	// anything else here keeps one claim from having two ways to be written.
	if !q.Meets && (q.Winner != 0 || q.Amount != 0) {
		return false
	}
	sealed, ok := fields(q.Sealed, 1)
	if !ok {
		return false
	}
	context, ok := fields(q.Context, 1)
	if !ok {
		return false
	}
	proof, ok := splitProof(q.Proof)
	if !ok {
		return false
	}
	seals := strings.Split(q.Seals, ",")
	if len(seals) != parley.MaxOffers {
		return false
	}

	var meets uint64
	if q.Meets {
		meets = 1
	}
	inputs := make([][]byte, 0, 6+parley.MaxOffers)
	inputs = append(inputs, field(meets), field(uint64(q.Winner)), field(uint64(q.Amount)),
		sealed[0], field(uint64(q.Direction)), context[0])
	for _, s := range seals {
		if s == "" {
			inputs = append(inputs, field(0))
			continue
		}
		seal, ok := fields(s, 1)
		if !ok {
			return false
		}
		inputs = append(inputs, seal[0])
	}
	return groth16.Verify(closeKey, proof, inputs)
}

// Render explains what this realm is.
func Render(_ string) string {
	return "# Parley privacy rule: zero-knowledge\n\n" +
		"This realm checks the zero-knowledge proofs that keep a Parley request private. " +
		"A filler proves that the locked copy of their offer holds what is behind their seal. " +
		"The owner proves, with one proof, which sealed offer is best and whether it meets the sealed limit.\n\n" +
		"The limit and the offers that do not win are never shown.\n\n" +
		"It holds the two circuits' verifying keys and no coins.\n\n" +
		"**Testnet keys.** The keys come from a one-machine setup. Do not use them for real funds.\n"
}
