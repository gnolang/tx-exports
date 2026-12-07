package p256

type affinePoint struct {
	x, y u256
}

// gComb holds the precomputed 4-chunk comb table for NIST P-256 generator G:
// gComb[m] = (m0)*G + (m1)*(2^64*G) + (m2)*(2^128*G) + (m3)*(2^192*G).
var gComb = [16]affinePoint{
	1:  {x: u256{0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247}, y: u256{0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b}},
	2:  {x: u256{0x90e75cb48e14db63, 0x29493baaad651f7e, 0x8492592e326e25de, 0x0fa822bc2811aaa5}, y: u256{0xe41124545f462ee7, 0x34b1a65050fe82f5, 0x6f4ad4bcb3df188b, 0xbff44ae8f5dba80d}},
	3:  {x: u256{0x93391ce2097992af, 0xe96c98fd0d35f1fa, 0xb257c0de95e02789, 0x300a4bbc89d6726f}, y: u256{0xaa54a291c08127a0, 0x5bb1eeada9d806a5, 0x7f1ddb25ff1e3c6f, 0x72aac7e0d09b4644}},
	4:  {x: u256{0x57c84fc9d789bd85, 0xfc35ff7dc297eac3, 0xfb982fd588c6766e, 0x447d739beedb5e67}, y: u256{0x0c7e33c972e25b32, 0x3d349b95a7fae500, 0xe12e9d953a4aaff7, 0x2d4825ab834131ee}},
	5:  {x: u256{0x13949c932a1d367f, 0xef7fbd2b1a0a11b7, 0xddc6068bb91dfc60, 0xef9519328a9c72ff}, y: u256{0x196035a77376d8a8, 0x23183b0895ca1740, 0xc1ee9807022c219c, 0x611e9fc37dbb2c9b}},
	6:  {x: u256{0xcae2b1920b57f4bc, 0x2936df5ec6c9bc36, 0x7dea6482e11238bf, 0x550663797b51f5d8}, y: u256{0x44ffe216348a964c, 0x9fb3d576dbdefbe1, 0x0afa40018d9d50e5, 0x157164848aecb851}},
	7:  {x: u256{0xe48ecafffc5cde01, 0x7ccd84e70d715f26, 0xa2e8f483f43e4391, 0xeb5d7745b21141ea}, y: u256{0xcac917e2731a3479, 0x85f22cfe2844b645, 0x0990e6a158006cee, 0xeafd72ebdbecc17b}},
	8:  {x: u256{0x6cf20ffb313728be, 0x96439591a3c6b94a, 0x2736ff8344315fc5, 0xa6d39677a7849276}, y: u256{0xf2bab833c357f5f4, 0x824a920c2284059b, 0x66b8babd2d27ecdf, 0x674f84749b0b8816}},
	9:  {x: u256{0x2df48c04677c8a3e, 0x74e02f080203a56b, 0x31855f7db8c7fedb, 0x4e769e7672c9ddad}, y: u256{0xa4c36165b824bbb0, 0xfb9ae16f3b9122a5, 0x1ec0057206947281, 0x42b99082de830663}},
	10: {x: u256{0x6ef95150dda868b9, 0xd1f89e799c0ce131, 0x7fdc1ca008a1c478, 0x78878ef61c6ce04d}, y: u256{0x9c62b9121fe0d976, 0x6ace570ebde08d4f, 0xde53142c12309def, 0xb6cb3f5d7b72c321}},
	11: {x: u256{0x7f991ed2c31a3573, 0x5b82dd5bd54fb496, 0x595c5220812ffcae, 0x0c88bc4d716b1287}, y: u256{0x3a57bf635f48aca8, 0x7c8181f4df2564f3, 0x18d1b5b39c04e6aa, 0xdd5ddea3f3901dc6}},
	12: {x: u256{0xe96a79fb3e72ad0c, 0x43a0a28c42ba792f, 0xefe0a423083e49f3, 0x68f344af6b317466}, y: u256{0xcdfe17db3fb24d4a, 0x668bfc2271f5c626, 0x604ed93c24d67ff3, 0x31b9c405f8540a20}},
	13: {x: u256{0xd36b4789a2582e7f, 0x0d1a10144ec39c28, 0x663c62c3edbad7a0, 0x4052bf4b6f461db9}, y: u256{0x235a27c3188d25eb, 0xe724f33999bfcc5b, 0x862be6bd71d70cc8, 0xfecf4d5190b0fc61}},
	14: {x: u256{0x74346c10a1d4cfac, 0xafdf5cc08526a7a4, 0x123202a8f62bff7a, 0x1eddbae2c802e41a}, y: u256{0x8fa0af2dd603f844, 0x36e06b7e4c701917, 0x0c45f45273db33a0, 0x43104d86560ebcfc}},
	15: {x: u256{0x9615b5110d1d78e5, 0x66b0de3225c4744b, 0x0a4a46fb6aaf363a, 0xb48e26b484f7a21c}, y: u256{0x06ebb0f621a01b2d, 0xc004e4048b7b0f98, 0x64131bcdfed6f668, 0xfac015404d4d3dab}},
}

// CombTable stores a 4-chunk precomputed comb table for a registered P-256 public key Q,
// reducing every subsequent ECDSA verification from 256 point doublings down to 64.
type CombTable struct {
	pts [16]affinePoint
}

// BuildCombTable validates Q on NIST P-256 and precomputes Q, 2^64*Q, 2^128*Q, 2^192*Q
// and all 15 non-zero combinations. Called once at Passkey account registration.
func BuildCombTable(qxBytes, qyBytes []byte) (*CombTable, bool) {
	qx, ok1 := u256FromBytes(qxBytes)
	qy, ok2 := u256FromBytes(qyBytes)
	if !ok1 || !ok2 || !isOnCurve(qx, qy) {
		return nil, false
	}

	var basis [4]affinePoint
	basis[0] = affinePoint{x: qx, y: qy}

	// Compute 2^64*Q, 2^128*Q, 2^192*Q in Jacobian, converting once per 64 doublings.
	cur := jPoint{x: qx, y: qy, z: feOne}
	for b := 1; b < 4; b++ {
		for i := 0; i < 64; i++ {
			cur = doubleJacobian(cur)
		}
		zInv := feInv(cur.z)
		zInv2 := feSquare(zInv)
		zInv3 := feMul(zInv2, zInv)
		basis[b] = affinePoint{
			x: feMul(cur.x, zInv2),
			y: feMul(cur.y, zInv3),
		}
		cur = jPoint{x: basis[b].x, y: basis[b].y, z: feOne}
	}

	tbl := &CombTable{}
	tbl.pts[1] = basis[0]
	tbl.pts[2] = basis[1]
	tbl.pts[4] = basis[2]
	tbl.pts[8] = basis[3]

	for m := 3; m < 16; m++ {
		if m == 4 || m == 8 {
			continue
		}
		// Split m into lowest set bit and remainder
		low := m & -m
		rest := m ^ low
		ax, ay, ok := affineAdd(tbl.pts[rest].x, tbl.pts[rest].y, tbl.pts[low].x, tbl.pts[low].y)
		if !ok {
			return nil, false
		}
		tbl.pts[m] = affinePoint{x: ax, y: ay}
	}
	return tbl, true
}

// VerifyWithComb verifies an ECDSA P-256 signature using a precomputed CombTable in only 64 doublings.
func VerifyWithComb(tbl *CombTable, digest, rBytes, sBytes []byte) bool {
	if tbl == nil || (u256IsZero(tbl.pts[1].x) && u256IsZero(tbl.pts[1].y)) || len(digest) != 32 {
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
	for i := 63; i >= 0; i-- {
		if !u256IsZero(acc.z) {
			acc = doubleJacobian(acc)
		}
		bit := uint(i)
		mg := ((u1[0] >> bit) & 1) |
			(((u1[1] >> bit) & 1) << 1) |
			(((u1[2] >> bit) & 1) << 2) |
			(((u1[3] >> bit) & 1) << 3)
		if mg != 0 {
			pt := gComb[mg]
			acc = addMixed(acc, pt.x, pt.y)
		}
		mq := ((u2[0] >> bit) & 1) |
			(((u2[1] >> bit) & 1) << 1) |
			(((u2[2] >> bit) & 1) << 2) |
			(((u2[3] >> bit) & 1) << 3)
		if mq != 0 {
			pt := tbl.pts[mq]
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

// VerifyDERWithComb verifies a WebAuthn DER signature using a precomputed CombTable (64 doublings).
func VerifyDERWithComb(tbl *CombTable, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return VerifyWithComb(tbl, digest, r, s)
}

// VerifyLowSWithComb enforces canonical low-S using a precomputed CombTable.
func VerifyLowSWithComb(tbl *CombTable, digest, rBytes, sBytes []byte) bool {
	if !IsLowS(sBytes) {
		return false
	}
	return VerifyWithComb(tbl, digest, rBytes, sBytes)
}

// VerifyDERLowSWithComb verifies a WebAuthn DER signature with CombTable and enforces canonical low-S.
func VerifyDERLowSWithComb(tbl *CombTable, digest, derSig []byte) bool {
	r, s, ok := ParseDERSignature(derSig)
	if !ok {
		return false
	}
	return VerifyLowSWithComb(tbl, digest, r, s)
}
