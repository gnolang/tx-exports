package p256

type affinePoint struct {
	x, y u256
}

// CombTable stores an 8-chunk Split-Comb table (two 4-bit sub-tables of 16 affine points each:
// lo = {Q, 2^32*Q, 2^64*Q, 2^96*Q} and hi = {2^128*Q, 2^160*Q, 2^192*Q, 2^224*Q}).
// Paired with the compile-time 256-entry 8-chunk table gComb8 for generator G,
// every subsequent ECDSA P-256 verification runs in only 31 point doublings (down from 256
// in baseline and 63 in 4-chunk Comb) while keeping per-account storage to just 32 points.
type CombTable struct {
	lo [16]affinePoint
	hi [16]affinePoint
}

// batchJacobianToAffine converts Jacobian points to affine coordinates using Montgomery's
// simultaneous inversion trick: only 1 feInv call for the entire batch instead of N inversions.
func batchJacobianToAffine(pts []jPoint) ([]affinePoint, bool) {
	n := len(pts)
	out := make([]affinePoint, n)
	if n == 0 {
		return out, true
	}
	prods := make([]u256, n)
	prods[0] = pts[0].z
	if u256IsZero(prods[0]) {
		return nil, false
	}
	for i := 1; i < n; i++ {
		if u256IsZero(pts[i].z) {
			return nil, false
		}
		prods[i] = feMul(prods[i-1], pts[i].z)
	}
	inv := feInv(prods[n-1])
	for i := n - 1; i >= 0; i-- {
		var zi u256
		if i > 0 {
			zi = feMul(inv, prods[i-1])
			inv = feMul(inv, pts[i].z)
		} else {
			zi = inv
		}
		z2 := feSquare(zi)
		z3 := feMul(z2, zi)
		out[i] = affinePoint{
			x: feMul(pts[i].x, z2),
			y: feMul(pts[i].y, z3),
		}
	}
	return out, true
}

// BuildCombTable validates Q on NIST P-256 and precomputes the 8-chunk Split-Comb table
// (30 non-zero affine combinations) using Montgomery batch inversion (only 2 feInv calls total).
func BuildCombTable(qxBytes, qyBytes []byte) (*CombTable, bool) {
	qx, ok1 := u256FromBytes(qxBytes)
	qy, ok2 := u256FromBytes(qyBytes)
	if !ok1 || !ok2 || !isOnCurve(qx, qy) {
		return nil, false
	}

	// Step 1: Compute 2^(32*k)*Q for k = 1..7 in Jacobian, then batch-convert to affine (1 feInv).
	jBasis := make([]jPoint, 7)
	cur := jPoint{x: qx, y: qy, z: feOne}
	for b := 0; b < 7; b++ {
		for i := 0; i < 32; i++ {
			cur = doubleJacobian(cur)
		}
		jBasis[b] = cur
	}
	affBasis, ok := batchJacobianToAffine(jBasis)
	if !ok {
		return nil, false
	}

	var basis [8]affinePoint
	basis[0] = affinePoint{x: qx, y: qy}
	for b := 0; b < 7; b++ {
		basis[b+1] = affBasis[b]
	}

	// Step 2: Build 11 non-basis combinations for lo (basis[0..3]) and 11 for hi (basis[4..7])
	// in Jacobian via addMixed, then batch-convert all 22 combinations with 1 single feInv!
	var jLo [16]jPoint
	var jHi [16]jPoint
	jLo[1] = jPoint{x: basis[0].x, y: basis[0].y, z: feOne}
	jLo[2] = jPoint{x: basis[1].x, y: basis[1].y, z: feOne}
	jLo[4] = jPoint{x: basis[2].x, y: basis[2].y, z: feOne}
	jLo[8] = jPoint{x: basis[3].x, y: basis[3].y, z: feOne}

	jHi[1] = jPoint{x: basis[4].x, y: basis[4].y, z: feOne}
	jHi[2] = jPoint{x: basis[5].x, y: basis[5].y, z: feOne}
	jHi[4] = jPoint{x: basis[6].x, y: basis[6].y, z: feOne}
	jHi[8] = jPoint{x: basis[7].x, y: basis[7].y, z: feOne}

	batchPts := make([]jPoint, 0, 22)
	batchIdx := make([]int, 0, 22)

	for m := 3; m < 16; m++ {
		if m == 4 || m == 8 {
			continue
		}
		low := m & -m
		rest := m ^ low
		var lowBit int
		switch low {
		case 1:
			lowBit = 0
		case 2:
			lowBit = 1
		case 4:
			lowBit = 2
		case 8:
			lowBit = 3
		}
		jLo[m] = addMixed(jLo[rest], basis[lowBit].x, basis[lowBit].y)
		jHi[m] = addMixed(jHi[rest], basis[4+lowBit].x, basis[4+lowBit].y)
		batchPts = append(batchPts, jLo[m])
		batchPts = append(batchPts, jHi[m])
		batchIdx = append(batchIdx, m)
	}

	converted, ok := batchJacobianToAffine(batchPts)
	if !ok {
		return nil, false
	}

	tbl := &CombTable{}
	tbl.lo[1] = basis[0]
	tbl.lo[2] = basis[1]
	tbl.lo[4] = basis[2]
	tbl.lo[8] = basis[3]

	tbl.hi[1] = basis[4]
	tbl.hi[2] = basis[5]
	tbl.hi[4] = basis[6]
	tbl.hi[8] = basis[7]

	for i, m := range batchIdx {
		tbl.lo[m] = converted[2*i]
		tbl.hi[m] = converted[2*i+1]
	}
	return tbl, true
}

// VerifyWithComb verifies an ECDSA P-256 signature using the 8-chunk CombTable in only 31 doublings.
func VerifyWithComb(tbl *CombTable, digest, rBytes, sBytes []byte) bool {
	if tbl == nil || (u256IsZero(tbl.lo[1].x) && u256IsZero(tbl.lo[1].y)) || len(digest) != 32 {
		return false
	}
	r, ok1 := u256FromBytes(rBytes)
	s, ok2 := u256FromBytes(sBytes)
	z, ok3 := u256FromBytes(digest)
	if !ok1 || !ok2 || !ok3 {
		return false
	}
	if u256IsZero(r) || u256Cmp(r, nLimbs) >= 0 || u256IsZero(s) || u256Cmp(s, nLimbs) >= 0 {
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

	var acc jPoint
	for i := 31; i >= 0; i-- {
		if !u256IsZero(acc.z) {
			acc = doubleJacobian(acc)
		}
		bLo := uint(i)
		bHi := uint(i + 32)

		mgLo := ((u1[0] >> bLo) & 1) |
			(((u1[0] >> bHi) & 1) << 1) |
			(((u1[1] >> bLo) & 1) << 2) |
			(((u1[1] >> bHi) & 1) << 3)
		if mgLo != 0 {
			pt := gCombLo[mgLo]
			acc = addMixed(acc, pt.x, pt.y)
		}

		mgHi := ((u1[2] >> bLo) & 1) |
			(((u1[2] >> bHi) & 1) << 1) |
			(((u1[3] >> bLo) & 1) << 2) |
			(((u1[3] >> bHi) & 1) << 3)
		if mgHi != 0 {
			pt := gCombHi[mgHi]
			acc = addMixed(acc, pt.x, pt.y)
		}

		mqLo := ((u2[0] >> bLo) & 1) |
			(((u2[0] >> bHi) & 1) << 1) |
			(((u2[1] >> bLo) & 1) << 2) |
			(((u2[1] >> bHi) & 1) << 3)
		if mqLo != 0 {
			pt := tbl.lo[mqLo]
			acc = addMixed(acc, pt.x, pt.y)
		}

		mqHi := ((u2[2] >> bLo) & 1) |
			(((u2[2] >> bHi) & 1) << 1) |
			(((u2[3] >> bLo) & 1) << 2) |
			(((u2[3] >> bHi) & 1) << 3)
		if mqHi != 0 {
			pt := tbl.hi[mqHi]
			acc = addMixed(acc, pt.x, pt.y)
		}
	}

	if u256IsZero(acc.z) {
		return false
	}
	zInv := feInv(acc.z)
	zInv2 := feSquare(zInv)
	rx := feMul(acc.x, zInv2)
	if u256Cmp(rx, nLimbs) >= 0 {
		rx = subRaw(rx, nLimbs)
	}
	return rx == r
}

// VerifyDERWithComb verifies a WebAuthn DER signature using the 8-chunk CombTable (31 doublings).
func VerifyDERWithComb(tbl *CombTable, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return VerifyWithComb(tbl, digest, r, s)
}

// VerifyLowSWithComb enforces canonical low-S using the 8-chunk CombTable.
func VerifyLowSWithComb(tbl *CombTable, digest, rBytes, sBytes []byte) bool {
	if !IsLowS(sBytes) {
		return false
	}
	return VerifyWithComb(tbl, digest, rBytes, sBytes)
}

// VerifyDERLowSWithComb parses strict ASN.1 DER and verifies canonical low-S using CombTable.
func VerifyDERLowSWithComb(tbl *CombTable, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return VerifyLowSWithComb(tbl, digest, r, s)
}
