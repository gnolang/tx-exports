package p256

import "errors"

// Curve parameter b for NIST P-256: y^2 = x^3 - 3x + b (mod p)
// b = 5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b
var feB = fe{
	0x27d2604b, 0x3bce3c3e, 0xcc53b0f6, 0x651d06b0,
	0x769886bc, 0xb3ebbd55, 0xaa3a93e7, 0x5ac635d8,
}

type affPoint struct {
	x, y fe
}

type jacPoint struct {
	x, y, z fe
}

// CombTable holds the 15 precomputed affine combinations of {Q, 2^64*Q, 2^128*Q, 2^192*Q}
// for a registered NIST P-256 public key Q, enabling 4-Slice Joint Comb verification
// in ~441M gas (4.2x faster than naive Shamir).
type CombTable struct {
	Points [16]affPoint
}

// Precomputed odd multiples (2*i + 1) * G for wNAF-5 stateless verification.
var oddG = [16]affPoint{
	{fe{0xd898c296, 0xf4a13945, 0x2deb33a0, 0x77037d81, 0x63a440f2, 0xf8bce6e5, 0xe12c4247, 0x6b17d1f2}, fe{0x37bf51f5, 0xcbb64068, 0x6b315ece, 0x2bce3357, 0x7c0f9e16, 0x8ee7eb4a, 0xfe1a7f9b, 0x4fe342e2}},
	{fe{0xc6e7fd6c, 0xfb41661b, 0xefada985, 0xe6c6b721, 0x1d4bf165, 0xc8f7ef95, 0xa6330a44, 0x5ecbe4d1}, fe{0xa27d5032, 0x9a79b127, 0x384fb83d, 0xd82ab036, 0x1a64a2ec, 0x374b06ce, 0x4998ff7e, 0x8734640c}},
	{fe{0xc3d033ed, 0x21554a0d, 0x1f5be524, 0xef8c82fd, 0x08668fdf, 0xd784c856, 0x515140d2, 0x51590b7a}, fe{0xfda16da4, 0xd1d0bb44, 0xd4d80888, 0x0d012f00, 0xbf8a7926, 0x8ae1bf36, 0x904a727d, 0xe0c17da8}},
	{fe{0x3187b2a3, 0x30062870, 0xa80fef5b, 0x7ef9f8b8, 0x7c01fb60, 0x25bb3066, 0xa0bf7b46, 0x8e533b6f}, fe{0xc1f400b4, 0xc55e1a86, 0xcb041b21, 0x53c73633, 0xa6f59000, 0x6d069f83, 0xe0331836, 0x73eb1dbd}},
	{fe{0x90949ee0, 0xd79e8a4b, 0x2c6df8b3, 0x9e0acb8c, 0x1d71f872, 0x878938d5, 0xfedf0b71, 0xea68d7b6}, fe{0x4dd048fa, 0xe85a224a, 0xa4de823f, 0x4d714fea, 0x4a8ea0c8, 0x87014a96, 0x72c9fce7, 0x2a2744c9}},
	{fe{0x74bc21d1, 0x433391d3, 0x255048bf, 0x16742ed0, 0xb0c21cda, 0x0638379d, 0x883b4c59, 0x3ed113b7}, fe{0xe82a3740, 0xe2f8eefc, 0x5e9889da, 0x090d04da, 0xa4f4c68a, 0x24c843af, 0xccc4c8a2, 0x9099209a}},
	{fe{0x46072c01, 0x98e15d9d, 0x65ead58a, 0x792e284b, 0xd85ee2fc, 0x61805df2, 0xe0ac495a, 0x177c837a}, fe{0xefc7bfd8, 0x9c43bbe2, 0xa1fb4df3, 0x26ee14c3, 0xb40f4e72, 0xa24091ad, 0x4ebea558, 0x63bb58cd}},
	{fe{0xe59b9d5f, 0x63668c63, 0xde3a0ef1, 0xae03af92, 0x99888265, 0xadfb3789, 0x971abae7, 0xf0454dc6}, fe{0x0d034f36, 0x47e59cde, 0x75b5fa3f, 0x2a3b21ce, 0x1f9643e6, 0x4e6594e5, 0x592e2d1f, 0xb5b93ee3}},
	{fe{0x4738a73e, 0xba1abce3, 0xf0d64af8, 0x5fa68678, 0x6f75301a, 0x9c0984b6, 0xc0f1cc3a, 0x47776904}, fe{0x71f1fcdc, 0x32f787ff, 0x28d5733f, 0x81b28044, 0x77648e83, 0x62318565, 0xb5b95728, 0xaa005ee6}},
	{fe{0xab03ed83, 0xc1fc7b74, 0x57884895, 0x782c4522, 0x7108c507, 0xce39b7c1, 0x102c0c25, 0xcb6d2861}, fe{0x2bcecdaa, 0xe3915075, 0x30fa3e03, 0xa496716e, 0x0d6d6ce4, 0x5c35e710, 0x24d9ef51, 0x58d7614b}},
	{fe{0x67399e83, 0xfd76364e, 0xf42b1523, 0x3a582139, 0xb473bca5, 0x2e4ac86e, 0x86637c7b, 0x3250fcf6}, fe{0x71d48c09, 0x15de24a0, 0x3b566a82, 0x897cd3c3, 0x1d7eb88c, 0x97b3090d, 0x667d3593, 0x42e7c342}},
	{fe{0x45ca7896, 0x672e5730, 0xdf64a4fe, 0x3c0bc0a5, 0xd4583fa6, 0xd28a3e39, 0x9c2640d7, 0x0e91c723}, fe{0x3140ad55, 0x13804654, 0x75e7a5ae, 0x7e688335, 0xb8e0bd6d, 0x1a22733b, 0x550dba22, 0x5df65c3b}},
	{fe{0xf200d687, 0x84a4dc45, 0xb76f1b24, 0x41652fc5, 0x8c07fa84, 0x85f4f52d, 0x4b0c0bb6, 0x3a67e255}, fe{0x02f79324, 0xa9ed16b3, 0x35a7618a, 0x8c188af7, 0x163afb0d, 0x26daf267, 0x2f1fcf43, 0x27d0f187}},
	{fe{0x3b0883d1, 0xf2e20117, 0x683e54ab, 0x576355bd, 0x4611f378, 0xdeba2fac, 0x19d80d51, 0x184ffa58}, fe{0x60906e6f, 0x20d242c2, 0x63f04916, 0x45bdeccc, 0x26cb9995, 0xa4c6d908, 0x6688f359, 0xc0a66e27}},
	{fe{0x1c784def, 0xdedd693d, 0x88b58a41, 0xfd8cd1c6, 0x90853b8c, 0xa7c36da0, 0xfa195b07, 0xd6d33ade}, fe{0x93d1bca6, 0x550c1245, 0x4b95eded, 0x09a166ab, 0x558a5dcb, 0x3f78245f, 0xee195d7e, 0x84aaba16}},
	{fe{0xa1b45b8b, 0x3e3f9aa0, 0x52a95b3e, 0xfac9db7d, 0xa7ae9aa0, 0xa85da026, 0x2dc7e05d, 0x301d9e50}, fe{0xa17ee267, 0xd58db6ae, 0x6887ca61, 0x298d9ae4, 0x6b017d72, 0xe0d23c02, 0xb3061223, 0x6551b6f6}},
}

// Precomputed 4-slice comb table for G: combinations of (2^0, 2^64, 2^128, 2^192) * G.
var combG = [16]affPoint{
	{},
	{fe{0xd898c296, 0xf4a13945, 0x2deb33a0, 0x77037d81, 0x63a440f2, 0xf8bce6e5, 0xe12c4247, 0x6b17d1f2}, fe{0x37bf51f5, 0xcbb64068, 0x6b315ece, 0x2bce3357, 0x7c0f9e16, 0x8ee7eb4a, 0xfe1a7f9b, 0x4fe342e2}},
	{fe{0x8e14db63, 0x90e75cb4, 0xad651f7e, 0x29493baa, 0x326e25de, 0x8492592e, 0x2811aaa5, 0x0fa822bc}, fe{0x5f462ee7, 0xe4112454, 0x50fe82f5, 0x34b1a650, 0xb3df188b, 0x6f4ad4bc, 0xf5dba80d, 0xbff44ae8}},
	{fe{0x097992af, 0x93391ce2, 0x0d35f1fa, 0xe96c98fd, 0x95e02789, 0xb257c0de, 0x89d6726f, 0x300a4bbc}, fe{0xc08127a0, 0xaa54a291, 0xa9d806a5, 0x5bb1eead, 0xff1e3c6f, 0x7f1ddb25, 0xd09b4644, 0x72aac7e0}},
	{fe{0xd789bd85, 0x57c84fc9, 0xc297eac3, 0xfc35ff7d, 0x88c6766e, 0xfb982fd5, 0xeedb5e67, 0x447d739b}, fe{0x72e25b32, 0x0c7e33c9, 0xa7fae500, 0x3d349b95, 0x3a4aaff7, 0xe12e9d95, 0x834131ee, 0x2d4825ab}},
	{fe{0x2a1d367f, 0x13949c93, 0x1a0a11b7, 0xef7fbd2b, 0xb91dfc60, 0xddc6068b, 0x8a9c72ff, 0xef951932}, fe{0x7376d8a8, 0x196035a7, 0x95ca1740, 0x23183b08, 0x022c219c, 0xc1ee9807, 0x7dbb2c9b, 0x611e9fc3}},
	{fe{0x0b57f4bc, 0xcae2b192, 0xc6c9bc36, 0x2936df5e, 0xe11238bf, 0x7dea6482, 0x7b51f5d8, 0x55066379}, fe{0x348a964c, 0x44ffe216, 0xdbdefbe1, 0x9fb3d576, 0x8d9d50e5, 0x0afa4001, 0x8aecb851, 0x15716484}},
	{fe{0xfc5cde01, 0xe48ecaff, 0x0d715f26, 0x7ccd84e7, 0xf43e4391, 0xa2e8f483, 0xb21141ea, 0xeb5d7745}, fe{0x731a3479, 0xcac917e2, 0x2844b645, 0x85f22cfe, 0x58006cee, 0x0990e6a1, 0xdbecc17b, 0xeafd72eb}},
	{fe{0x313728be, 0x6cf20ffb, 0xa3c6b94a, 0x96439591, 0x44315fc5, 0x2736ff83, 0xa7849276, 0xa6d39677}, fe{0xc357f5f4, 0xf2bab833, 0x2284059b, 0x824a920c, 0x2d27ecdf, 0x66b8babd, 0x9b0b8816, 0x674f8474}},
	{fe{0x677c8a3e, 0x2df48c04, 0x0203a56b, 0x74e02f08, 0xb8c7fedb, 0x31855f7d, 0x72c9ddad, 0x4e769e76}, fe{0xb824bbb0, 0xa4c36165, 0x3b9122a5, 0xfb9ae16f, 0x06947281, 0x1ec00572, 0xde830663, 0x42b99082}},
	{fe{0xdda868b9, 0x6ef95150, 0x9c0ce131, 0xd1f89e79, 0x08a1c478, 0x7fdc1ca0, 0x1c6ce04d, 0x78878ef6}, fe{0x1fe0d976, 0x9c62b912, 0xbde08d4f, 0x6ace570e, 0x12309def, 0xde53142c, 0x7b72c321, 0xb6cb3f5d}},
	{fe{0xc31a3573, 0x7f991ed2, 0xd54fb496, 0x5b82dd5b, 0x812ffcae, 0x595c5220, 0x716b1287, 0x0c88bc4d}, fe{0x5f48aca8, 0x3a57bf63, 0xdf2564f3, 0x7c8181f4, 0x9c04e6aa, 0x18d1b5b3, 0xf3901dc6, 0xdd5ddea3}},
	{fe{0x3e72ad0c, 0xe96a79fb, 0x42ba792f, 0x43a0a28c, 0x083e49f3, 0xefe0a423, 0x6b317466, 0x68f344af}, fe{0x3fb24d4a, 0xcdfe17db, 0x71f5c626, 0x668bfc22, 0x24d67ff3, 0x604ed93c, 0xf8540a20, 0x31b9c405}},
	{fe{0xa2582e7f, 0xd36b4789, 0x4ec39c28, 0x0d1a1014, 0xedbad7a0, 0x663c62c3, 0x6f461db9, 0x4052bf4b}, fe{0x188d25eb, 0x235a27c3, 0x99bfcc5b, 0xe724f339, 0x71d70cc8, 0x862be6bd, 0x90b0fc61, 0xfecf4d51}},
	{fe{0xa1d4cfac, 0x74346c10, 0x8526a7a4, 0xafdf5cc0, 0xf62bff7a, 0x123202a8, 0xc802e41a, 0x1eddbae2}, fe{0xd603f844, 0x8fa0af2d, 0x4c701917, 0x36e06b7e, 0x73db33a0, 0x0c45f452, 0x560ebcfc, 0x43104d86}},
	{fe{0x0d1d78e5, 0x9615b511, 0x25c4744b, 0x66b0de32, 0x6aaf363a, 0x0a4a46fb, 0x84f7a21c, 0xb48e26b4}, fe{0x21a01b2d, 0x06ebb0f6, 0x8b7b0f98, 0xc004e404, 0xfed6f668, 0x64131bcd, 0x4d4d3dab, 0xfac01540}},
}

func isOnCurveFe(x, y *fe, buf []byte) bool {
	if feIsZero(x) && feIsZero(y) {
		return false
	}
	var y2, x2, x3, threeX, rhs fe
	feSqr(&y2, y, buf)
	feSqr(&x2, x, buf)
	feMul(&x3, &x2, x)
	feAdd(&threeX, x, x)
	feAdd(&threeX, &threeX, x)
	feSub(&rhs, &x3, &threeX)
	feAdd(&rhs, &rhs, &feB)
	return feEqual(&y2, &rhs)
}

// IsOnCurve reports whether (x, y) is a valid affine point on NIST P-256
// (strictly enforcing 32-byte inputs, x < p, y < p, not infinity, and y^2 == x^3 - 3x + b mod p).
func IsOnCurve(x, y []byte) bool {
	fx, ok := feFromBytesStrict(x)
	if !ok {
		return false
	}
	fy, ok := feFromBytesStrict(y)
	if !ok {
		return false
	}
	buf := make([]byte, 32)
	return isOnCurveFe(&fx, &fy, buf)
}

// ParseUncompressedPubKey parses a 65-byte SEC1 uncompressed public key (0x04 || X || Y)
// and verifies that (X, Y) lies on NIST P-256.
func ParseUncompressedPubKey(raw []byte) (x, y []byte, err error) {
	if len(raw) != 65 || raw[0] != 0x04 {
		return nil, nil, errors.New("p256: invalid uncompressed public key format")
	}
	x = make([]byte, 32)
	y = make([]byte, 32)
	copy(x, raw[1:33])
	copy(y, raw[33:65])
	if !IsOnCurve(x, y) {
		return nil, nil, errors.New("p256: public key not on NIST P-256 curve")
	}
	return x, y, nil
}

// dbl-2001-b (a = -3): 3M + 5S using native crypto/modexp squaring.
func jacDouble(out, p *jacPoint, buf []byte) {
	if feIsZero(&p.z) || feIsZero(&p.y) {
		*out = jacPoint{}
		return
	}
	var delta, gamma, beta, alpha, t1, t2, x3, y3, z3 fe
	feSqr(&delta, &p.z, buf)
	feSqr(&gamma, &p.y, buf)
	feMul(&beta, &p.x, &gamma)
	feSub(&t1, &p.x, &delta)
	feAdd(&t2, &p.x, &delta)
	feMul(&alpha, &t1, &t2)
	feAdd(&t1, &alpha, &alpha)
	feAdd(&alpha, &t1, &alpha)

	feSqr(&x3, &alpha, buf)
	feAdd(&t1, &beta, &beta)
	feAdd(&t1, &t1, &t1)
	feAdd(&t2, &t1, &t1)
	feSub(&x3, &x3, &t2)

	feAdd(&t2, &p.y, &p.z)
	feSqr(&z3, &t2, buf)
	feSub(&z3, &z3, &gamma)
	feSub(&z3, &z3, &delta)

	feSub(&t1, &t1, &x3)
	feMul(&y3, &alpha, &t1)
	feSqr(&t2, &gamma, buf)
	feAdd(&t2, &t2, &t2)
	feAdd(&t2, &t2, &t2)
	feAdd(&t2, &t2, &t2)
	feSub(&y3, &y3, &t2)

	out.x = x3
	out.y = y3
	out.z = z3
}

// madd-2007-bl: mixed Jacobian + Affine addition (7M + 4S).
func jacAddMixed(out, p *jacPoint, qx, qy *fe, buf []byte) {
	if feIsZero(&p.z) {
		out.x = *qx
		out.y = *qy
		out.z = fe{1}
		return
	}
	var z1z1, u2, s2, h, hh, i, j, r, v, t1, t2, x3, y3, z3 fe
	feSqr(&z1z1, &p.z, buf)
	feMul(&u2, qx, &z1z1)
	feMul(&s2, qy, &p.z)
	feMul(&s2, &s2, &z1z1)
	feSub(&h, &u2, &p.x)
	feSub(&r, &s2, &p.y)
	if feIsZero(&h) {
		if feIsZero(&r) {
			jacDouble(out, p, buf)
			return
		}
		*out = jacPoint{}
		return
	}
	feAdd(&r, &r, &r)
	feSqr(&hh, &h, buf)
	feAdd(&i, &hh, &hh)
	feAdd(&i, &i, &i)
	feMul(&j, &h, &i)
	feMul(&v, &p.x, &i)

	feSqr(&x3, &r, buf)
	feSub(&x3, &x3, &j)
	feAdd(&t1, &v, &v)
	feSub(&x3, &x3, &t1)

	feSub(&t1, &v, &x3)
	feMul(&y3, &r, &t1)
	feMul(&t2, &p.y, &j)
	feAdd(&t2, &t2, &t2)
	feSub(&y3, &y3, &t2)

	feAdd(&t1, &p.z, &h)
	feSqr(&z3, &t1, buf)
	feSub(&z3, &z3, &z1z1)
	feSub(&z3, &z3, &hh)

	out.x = x3
	out.y = y3
	out.z = z3
}

// jacAdd computes full Jacobian addition p + q.
func jacAdd(out, p, q *jacPoint, buf []byte) {
	if feIsZero(&p.z) {
		*out = *q
		return
	}
	if feIsZero(&q.z) {
		*out = *p
		return
	}
	var z1z1, z2z2, u1, u2, s1, s2, h, i, j, r, v, t1, t2, x3, y3, z3 fe
	feSqr(&z1z1, &p.z, buf)
	feSqr(&z2z2, &q.z, buf)
	feMul(&u1, &p.x, &z2z2)
	feMul(&u2, &q.x, &z1z1)
	feMul(&s1, &p.y, &q.z)
	feMul(&s1, &s1, &z2z2)
	feMul(&s2, &q.y, &p.z)
	feMul(&s2, &s2, &z1z1)
	feSub(&h, &u2, &u1)
	feSub(&r, &s2, &s1)
	if feIsZero(&h) {
		if feIsZero(&r) {
			jacDouble(out, p, buf)
			return
		}
		*out = jacPoint{}
		return
	}
	feAdd(&r, &r, &r)
	feAdd(&i, &h, &h)
	feSqr(&i, &i, buf)
	feMul(&j, &h, &i)
	feMul(&v, &u1, &i)
	feSqr(&x3, &r, buf)
	feSub(&x3, &x3, &j)
	feAdd(&t1, &v, &v)
	feSub(&x3, &x3, &t1)
	feSub(&t1, &v, &x3)
	feMul(&y3, &r, &t1)
	feMul(&t2, &s1, &j)
	feAdd(&t2, &t2, &t2)
	feSub(&y3, &y3, &t2)
	feMul(&z3, &p.z, &q.z)
	feMul(&z3, &z3, &h)
	feAdd(&z3, &z3, &z3)
	out.x = x3
	out.y = y3
	out.z = z3
}

// batchToAffine converts Jacobian points to affine using Montgomery's trick
// (a single crypto/modexp modular inversion for the entire batch).
func batchToAffine(pts []jacPoint, buf []byte) []affPoint {
	n := len(pts)
	out := make([]affPoint, n)
	if n == 0 {
		return out
	}
	prods := make([]fe, n)
	prods[0] = pts[0].z
	for i := 1; i < n; i++ {
		feMul(&prods[i], &prods[i-1], &pts[i].z)
	}
	var invAll fe
	feInv(&invAll, &prods[n-1], buf)

	for i := n - 1; i >= 0; i-- {
		var zi fe
		if i > 0 {
			feMul(&zi, &invAll, &prods[i-1])
			feMul(&invAll, &invAll, &pts[i].z)
		} else {
			zi = invAll
		}
		var zi2, zi3 fe
		feSqr(&zi2, &zi, buf)
		feMul(&zi3, &zi2, &zi)
		feMul(&out[i].x, &pts[i].x, &zi2)
		feMul(&out[i].y, &pts[i].y, &zi3)
	}
	return out
}

// PrecomputeComb builds a 4-Slice CombTable for a validated P-256 public key (pubX, pubY).
// Intended to be called once at Passkey registration so every subsequent VerifyComb /
// VerifyCombLowS runs in ~441M gas instead of ~778M gas.
func PrecomputeComb(pubX, pubY []byte) (*CombTable, error) {
	qx, ok := feFromBytesStrict(pubX)
	if !ok {
		return nil, errors.New("p256: invalid pubX")
	}
	qy, ok := feFromBytesStrict(pubY)
	if !ok {
		return nil, errors.New("p256: invalid pubY")
	}
	buf := make([]byte, 32)
	if !isOnCurveFe(&qx, &qy, buf) {
		return nil, errors.New("p256: public key not on curve")
	}

	p0 := jacPoint{x: qx, y: qy, z: fe{1}}
	p1 := p0
	for i := 0; i < 64; i++ {
		jacDouble(&p1, &p1, buf)
	}
	p2 := p1
	for i := 0; i < 64; i++ {
		jacDouble(&p2, &p2, buf)
	}
	p3 := p2
	for i := 0; i < 64; i++ {
		jacDouble(&p3, &p3, buf)
	}
	bases := batchToAffine([]jacPoint{p1, p2, p3}, buf)
	bAff := [4]affPoint{{x: qx, y: qy}, bases[0], bases[1], bases[2]}

	tbl := &CombTable{}
	tbl.Points[1] = bAff[0]
	tbl.Points[2] = bAff[1]
	tbl.Points[4] = bAff[2]
	tbl.Points[8] = bAff[3]

	jacs := make([]jacPoint, 0, 11)
	idxs := make([]int, 0, 11)
	for m := 3; m < 16; m++ {
		if m == 4 || m == 8 {
			continue
		}
		var acc jacPoint
		for b := 0; b < 4; b++ {
			if (m>>uint(b))&1 == 1 {
				jacAddMixed(&acc, &acc, &bAff[b].x, &bAff[b].y, buf)
			}
		}
		jacs = append(jacs, acc)
		idxs = append(idxs, m)
	}
	conv := batchToAffine(jacs, buf)
	for i, m := range idxs {
		tbl.Points[m] = conv[i]
	}
	return tbl, nil
}
