// Package p256 implements pure-Gno ECDSA signature verification over NIST P-256
// (secp256r1) accelerated by Gno v1.8.1's native crypto/modexp precompile
// (quarter-square field multiplication + squaring-only a=-3 Jacobian doubling)
// and Shamir's simultaneous dual-scalar multiplication.
package p256

// PublicKey represents a validated uncompressed NIST P-256 point (X, Y).
type PublicKey struct {
	X []byte // 32-byte big-endian X
	Y []byte // 32-byte big-endian Y
}

// ParseUncompressedPubKey parses a 65-byte SEC1 uncompressed public key (0x04 || X || Y)
// or 64-byte raw (X || Y) key and validates curve membership on NIST P-256.
func ParseUncompressedPubKey(raw []byte) (*PublicKey, bool) {
	if len(raw) == 65 {
		if raw[0] != 0x04 {
			return nil, false
		}
		raw = raw[1:]
	}
	if len(raw) != 64 {
		return nil, false
	}
	xBytes := make([]byte, 32)
	yBytes := make([]byte, 32)
	copy(xBytes, raw[:32])
	copy(yBytes, raw[32:])
	if !IsOnCurveBytes(xBytes, yBytes) {
		return nil, false
	}
	return &PublicKey{X: xBytes, Y: yBytes}, true
}

// ParseCompressedPubKey parses a 33-byte SEC1 compressed NIST P-256 public key
// (0x02 || X for even Y, 0x03 || X for odd Y) and recovers Y via native modexp square root.
func ParseCompressedPubKey(raw []byte) (*PublicKey, bool) {
	if len(raw) != 33 || (raw[0] != 0x02 && raw[0] != 0x03) {
		return nil, false
	}
	parity := uint64(raw[0] & 1)
	x, ok := u256FromBytes(raw[1:])
	if !ok || u256Cmp(x, pLimbs) >= 0 {
		return nil, false
	}
	// rhs = x^3 - 3x + b (mod P)
	x2 := feSquare(x)
	x3 := feMul(x2, x)
	threeX := feAdd(feDouble(x), x)
	rhs := feAdd(feSub(x3, threeX), bStd)

	y, ok := feSqrt(rhs)
	if !ok {
		return nil, false
	}
	if (y[0] & 1) != parity {
		y = feSub(u256{}, y)
	}
	if !isOnCurve(x, y) {
		return nil, false
	}
	return &PublicKey{X: u256ToBytes(x), Y: u256ToBytes(y)}, true
}

// ParsePubKey parses any SEC1 NIST P-256 public key format:
// 33-byte compressed (0x02/0x03), 65-byte uncompressed (0x04), or 64-byte raw (X || Y).
func ParsePubKey(raw []byte) (*PublicKey, bool) {
	if len(raw) == 33 {
		return ParseCompressedPubKey(raw)
	}
	return ParseUncompressedPubKey(raw)
}

// IsOnCurveBytes checks whether 32-byte big-endian (x, y) lies on NIST P-256.
func IsOnCurveBytes(xBytes, yBytes []byte) bool {
	x, ok1 := u256FromBytes(xBytes)
	y, ok2 := u256FromBytes(yBytes)
	if !ok1 || !ok2 {
		return false
	}
	return isOnCurve(x, y)
}

func isOnCurve(x, y u256) bool {
	if u256Cmp(x, pLimbs) >= 0 || u256Cmp(y, pLimbs) >= 0 {
		return false
	}
	if u256IsZero(x) && u256IsZero(y) {
		return false
	}
	lhs := feSquare(y)
	x2 := feSquare(x)
	x3 := feMul(x2, x)
	threeX := feAdd(feDouble(x), x)
	rhs := feAdd(feSub(x3, threeX), bStd)
	return lhs == rhs
}

// IsLowS reports whether 32-byte big-endian scalar s satisfies 1 <= s <= floor(N/2).
func IsLowS(sBytes []byte) bool {
	s, ok := u256FromBytes(sBytes)
	if !ok || u256IsZero(s) || u256Cmp(s, nLimbs) >= 0 {
		return false
	}
	return u256Cmp(s, halfNLimbs) <= 0
}

// NormalizeS returns canonical low-S (s if s <= N/2, else N - s) as a 32-byte slice.
func NormalizeS(sBytes []byte) ([]byte, bool) {
	s, ok := u256FromBytes(sBytes)
	if !ok || u256IsZero(s) || u256Cmp(s, nLimbs) >= 0 {
		return nil, false
	}
	if u256Cmp(s, halfNLimbs) <= 0 {
		return u256ToBytes(s), true
	}
	return u256ToBytes(scalarSubN(s)), true
}

// Verify verifies an ECDSA P-256 signature (r, s) over a 32-byte digest against (qx, qy).
func Verify(qxBytes, qyBytes, digest, rBytes, sBytes []byte) bool {
	if len(digest) != 32 {
		return false
	}
	qx, ok1 := u256FromBytes(qxBytes)
	qy, ok2 := u256FromBytes(qyBytes)
	r, ok3 := u256FromBytes(rBytes)
	s, ok4 := u256FromBytes(sBytes)
	z, ok5 := u256FromBytes(digest)
	if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 {
		return false
	}
	if u256IsZero(r) || u256Cmp(r, nLimbs) >= 0 || u256IsZero(s) || u256Cmp(s, nLimbs) >= 0 {
		return false
	}
	if !isOnCurve(qx, qy) {
		return false
	}

	if u256Cmp(z, nLimbs) >= 0 {
		z = subRaw(z, nLimbs)
	}

	w, ok := scalarInvModN(s)
	if !ok {
		return false
	}
	u1 := scalarMulModN(z, w)
	u2 := scalarMulModN(r, w)

	rx, ok := shamirMultX(u1, u2, qx, qy)
	if !ok {
		return false
	}
	if u256Cmp(rx, nLimbs) >= 0 {
		rx = subRaw(rx, nLimbs)
	}
	return rx == r
}

// VerifyLowS enforces canonical low-S (s <= N/2) to prevent ECDSA signature malleability.
func VerifyLowS(qxBytes, qyBytes, digest, rBytes, sBytes []byte) bool {
	if !IsLowS(sBytes) {
		return false
	}
	return Verify(qxBytes, qyBytes, digest, rBytes, sBytes)
}

// VerifyDER verifies an ASN.1 DER-encoded ECDSA P-256 signature (WebAuthn format).
func VerifyDER(qxBytes, qyBytes, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return Verify(qxBytes, qyBytes, digest, r, s)
}

// VerifyDERLowS verifies an ASN.1 DER-encoded ECDSA P-256 signature and enforces canonical low-S.
func VerifyDERLowS(qxBytes, qyBytes, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return VerifyLowS(qxBytes, qyBytes, digest, r, s)
}

// ParseDERSignature strictly parses an ASN.1 DER ECDSA signature into 32-byte big-endian (r, s).
func ParseDERSignature(der []byte) ([]byte, []byte, bool) {
	if len(der) < 8 || der[0] != 0x30 {
		return nil, nil, false
	}
	seqLen := int(der[1])
	if seqLen+2 != len(der) {
		return nil, nil, false
	}
	r, nextPos, ok := parseDERInt32(der, 2)
	if !ok {
		return nil, nil, false
	}
	s, endPos, ok := parseDERInt32(der, nextPos)
	if !ok || endPos != len(der) {
		return nil, nil, false
	}
	return r, s, true
}

func parseDERInt32(der []byte, pos int) ([]byte, int, bool) {
	if pos+2 > len(der) || der[pos] != 0x02 {
		return nil, 0, false
	}
	n := int(der[pos+1])
	pos += 2
	if n <= 0 || n > 33 || pos+n > len(der) {
		return nil, 0, false
	}
	raw := der[pos : pos+n]
	if raw[0]&0x80 != 0 {
		return nil, 0, false
	}
	if n > 1 && raw[0] == 0x00 && raw[1]&0x80 == 0 {
		return nil, 0, false
	}
	if n == 33 {
		if raw[0] != 0x00 {
			return nil, 0, false
		}
		raw = raw[1:]
	}
	out := make([]byte, 32)
	copy(out[32-len(raw):], raw)
	return out, pos + n, true
}

// --- Squaring-Optimized Jacobian Coordinates (a = -3) ---

type jPoint struct {
	x, y, z u256
}

// doubleJacobian computes 2*P using 10 native modexp squarings (8 direct + 2 inside quarter-square feMul):
//   X2 = X^2, Y2 = Y^2, Y4 = (Y^2)^2, Z2 = Z^2, Z4 = (Z^2)^2
//   M = 3*(X2 - Z4)
//   S = 2*((X + Y2)^2 - X2 - Y4)
//   X3 = M^2 - 2*S
//   Y3 = M*(S - X3) - 8*Y4  (2 squarings via quarter-square)
//   Z3 = (Y + Z)^2 - Y2 - Z2
func doubleJacobian(pt jPoint) jPoint {
	if u256IsZero(pt.z) || u256IsZero(pt.y) {
		return jPoint{}
	}
	x2 := feSquare(pt.x)
	y2 := feSquare(pt.y)
	y4 := feSquare(y2)
	z2 := feSquare(pt.z)
	z4 := feSquare(z2)

	// M = 3*(X^2 - Z^4)
	diffXZ := feSub(x2, z4)
	m := feAdd(feDouble(diffXZ), diffXZ)

	// S = 2*((X + Y^2)^2 - X^2 - Y^4) = 4*X*Y^2
	s := feDouble(feSub(feSub(feSquare(feAdd(pt.x, y2)), x2), y4))

	// X3 = M^2 - 2*S
	x3 := feSub(feSquare(m), feDouble(s))

	// Y3 = M*(S - X3) - 8*Y^4
	eightY4 := feDouble(feDouble(feDouble(y4)))
	y3 := feSub(feMul(m, feSub(s, x3)), eightY4)

	// Z3 = (Y + Z)^2 - Y^2 - Z^2 = 2*Y*Z
	z3 := feSub(feSub(feSquare(feAdd(pt.y, pt.z)), y2), z2)

	return jPoint{x: x3, y: y3, z: z3}
}

func addMixed(pt jPoint, qx, qy u256) jPoint {
	if u256IsZero(pt.z) {
		return jPoint{x: qx, y: qy, z: feOne}
	}
	z1z1 := feSquare(pt.z)
	u2 := feMul(qx, z1z1)
	s2 := feMul(qy, feMul(z1z1, pt.z))
	h := feSub(u2, pt.x)
	r := feSub(s2, pt.y)

	if u256IsZero(h) {
		if u256IsZero(r) {
			return doubleJacobian(pt)
		}
		return jPoint{}
	}

	hh := feSquare(h)
	hhh := feMul(hh, h)
	v := feMul(pt.x, hh)

	x3 := feSub(feSub(feSquare(r), hhh), feDouble(v))
	y3 := feSub(feMul(r, feSub(v, x3)), feMul(pt.y, hhh))
	z3 := feMul(pt.z, h)

	return jPoint{x: x3, y: y3, z: z3}
}

func affineAdd(ax, ay, bx, by u256) (u256, u256, bool) {
	if ax == bx {
		if ay != by {
			return u256{}, u256{}, false
		}
		x2 := feSquare(ax)
		num := feSub(feAdd(feDouble(x2), x2), u256{3, 0, 0, 0})
		den := feDouble(ay)
		if u256IsZero(den) {
			return u256{}, u256{}, false
		}
		lam := feMul(num, feInv(den))
		rx := feSub(feSquare(lam), feDouble(ax))
		ry := feSub(feMul(lam, feSub(ax, rx)), ay)
		return rx, ry, true
	}
	num := feSub(by, ay)
	den := feSub(bx, ax)
	lam := feMul(num, feInv(den))
	rx := feSub(feSub(feSquare(lam), ax), bx)
	ry := feSub(feMul(lam, feSub(ax, rx)), ay)
	return rx, ry, true
}

func shamirMultX(u1, u2, qx, qy u256) (u256, bool) {
	gqX, gqY, hasGQ := affineAdd(gxStd, gyStd, qx, qy)

	var acc jPoint
	maxBits := u256BitLen(u1)
	if b2 := u256BitLen(u2); b2 > maxBits {
		maxBits = b2
	}

	for i := maxBits - 1; i >= 0; i-- {
		if !u256IsZero(acc.z) {
			acc = doubleJacobian(acc)
		}
		sel := (u256Bit(u1, i) << 1) | u256Bit(u2, i)
		switch sel {
		case 1:
			acc = addMixed(acc, qx, qy)
		case 2:
			acc = addMixed(acc, gxStd, gyStd)
		case 3:
			if hasGQ {
				acc = addMixed(acc, gqX, gqY)
			}
		}
	}

	if u256IsZero(acc.z) {
		return u256{}, false
	}
	zInv := feInv(acc.z)
	zInv2 := feSquare(zInv)
	return feMul(acc.x, zInv2), true
}
