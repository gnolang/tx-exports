package p256

import "bytes"

// checkProjectiveX checks whether affine X(acc) mod n == r without a field inversion:
//   - X == r * Z^2 (mod p), OR
//   - if r < p - n, X == (r + n) * Z^2 (mod p).
func checkProjectiveX(acc *jacPoint, rBytes []byte, buf []byte) bool {
	if feIsZero(&acc.z) {
		return false
	}
	rFe, ok := feFromBytesStrict(rBytes)
	if !ok {
		return false
	}
	var z2, rhs fe
	feSqr(&z2, &acc.z, buf)
	feMul(&rhs, &rFe, &z2)
	if feEqual(&acc.x, &rhs) {
		return true
	}
	// Handle rare case where affine x_R lies in [n, p-1] so x_R mod n == r
	if bytes.Compare(rBytes, p256PMinusNBytes) < 0 {
		rnBytes := bytesAdd32Carry(rBytes, p256NBytes)
		rnFe, ok := feFromBytesStrict(rnBytes[1:33])
		if ok {
			feMul(&rhs, &rnFe, &z2)
			if feEqual(&acc.x, &rhs) {
				return true
			}
		}
	}
	return false
}

// Verify verifies a NIST P-256 ECDSA signature (r, s) over 32-byte msgHash
// using stateless Joint wNAF (w=5 for G, w=4 for Q).
// Rejects off-curve keys, point at infinity, out-of-range coordinates, and r,s not in [1, n-1].
func Verify(pubX, pubY, msgHash, r, s []byte) bool {
	if len(msgHash) != 32 || !isValidScalar(r) || !isValidScalar(s) {
		return false
	}
	qx, ok := feFromBytesStrict(pubX)
	if !ok {
		return false
	}
	qy, ok := feFromBytesStrict(pubY)
	if !ok {
		return false
	}
	buf := make([]byte, 32)
	if !isOnCurveFe(&qx, &qy, buf) {
		return false
	}

	e := reduceModN(msgHash)
	w := scalarInvModN(s)
	u1 := scalarMulModN(e, w)
	u2 := scalarMulModN(r, w)

	// Precompute odd multiples {1Q, 3Q, 5Q, 7Q} with single batch inversion
	q1 := jacPoint{x: qx, y: qy, z: fe{1}}
	var q2, q3, q5, q7 jacPoint
	jacDouble(&q2, &q1, buf)
	jacAddMixed(&q3, &q2, &qx, &qy, buf)
	jacAdd(&q5, &q3, &q2, buf)
	jacAdd(&q7, &q5, &q2, buf)
	affs := batchToAffine([]jacPoint{q3, q5, q7}, buf)
	oddQ := [4]affPoint{
		{x: qx, y: qy},
		affs[0],
		affs[1],
		affs[2],
	}

	naf1 := computeWNAF(u1, 5)
	naf2 := computeWNAF(u2, 4)

	var acc jacPoint
	var negY fe
	for i := 256; i >= 0; i-- {
		if !feIsZero(&acc.z) {
			jacDouble(&acc, &acc, buf)
		}
		if d := naf1[i]; d != 0 {
			if d > 0 {
				pt := &oddG[(d-1)>>1]
				jacAddMixed(&acc, &acc, &pt.x, &pt.y, buf)
			} else {
				pt := &oddG[(-d-1)>>1]
				feNeg(&negY, &pt.y)
				jacAddMixed(&acc, &acc, &pt.x, &negY, buf)
			}
		}
		if d := naf2[i]; d != 0 {
			if d > 0 {
				pt := &oddQ[(d-1)>>1]
				jacAddMixed(&acc, &acc, &pt.x, &pt.y, buf)
			} else {
				pt := &oddQ[(-d-1)>>1]
				feNeg(&negY, &pt.y)
				jacAddMixed(&acc, &acc, &pt.x, &negY, buf)
			}
		}
	}
	return checkProjectiveX(&acc, r, buf)
}

// VerifyLowS is like Verify but additionally enforces canonical low-S (s <= n/2)
// to prevent ECDSA signature malleability.
func VerifyLowS(pubX, pubY, msgHash, r, s []byte) bool {
	if !IsLowS(s) {
		return false
	}
	return Verify(pubX, pubY, msgHash, r, s)
}

// VerifyComb verifies a NIST P-256 ECDSA signature using a precomputed 4-Slice CombTable
// (~441M gas on GnoVM v1.8.1 — 4.2x cheaper than naive Shamir).
func VerifyComb(table *CombTable, msgHash, r, s []byte) bool {
	if table == nil || feIsZero(&table.Points[1].x) {
		return false
	}
	if len(msgHash) != 32 || !isValidScalar(r) || !isValidScalar(s) {
		return false
	}
	buf := make([]byte, 32)
	e := reduceModN(msgHash)
	w := scalarInvModN(s)
	u1 := scalarMulModN(e, w)
	u2 := scalarMulModN(r, w)

	var acc jacPoint
	for i := 63; i >= 0; i-- {
		if !feIsZero(&acc.z) {
			jacDouble(&acc, &acc, buf)
		}
		m1 := getBit(u1, i) | (getBit(u1, i+64) << 1) | (getBit(u1, i+128) << 2) | (getBit(u1, i+192) << 3)
		if m1 != 0 {
			pt := &combG[m1]
			jacAddMixed(&acc, &acc, &pt.x, &pt.y, buf)
		}
		m2 := getBit(u2, i) | (getBit(u2, i+64) << 1) | (getBit(u2, i+128) << 2) | (getBit(u2, i+192) << 3)
		if m2 != 0 {
			pt := &table.Points[m2]
			jacAddMixed(&acc, &acc, &pt.x, &pt.y, buf)
		}
	}
	return checkProjectiveX(&acc, r, buf)
}

// VerifyCombLowS enforces canonical low-S (s <= n/2) and verifies via 4-Slice Joint Comb.
func VerifyCombLowS(table *CombTable, msgHash, r, s []byte) bool {
	if !IsLowS(s) {
		return false
	}
	return VerifyComb(table, msgHash, r, s)
}
