package slhdsa

// params holds one SLH-DSA parameter set (FIPS 205, Table 2) together with
// the values derived from it. Only the SHA2 security-category-1 hash
// instantiation (FIPS 205, Section 11.2.1) is implemented, so any parameter
// set with n = 16 that uses SHA2 can be expressed here.
type params struct {
	name string

	n   int // security parameter: hash output length in bytes
	h   int // total hypertree height
	d   int // number of hypertree layers
	hp  int // height of each XMSS tree (h' = h/d)
	a   int // height of each FORS tree
	k   int // number of FORS trees
	lgw int // log2 of the Winternitz parameter w
	m   int // H_msg output length in bytes

	// Derived values.
	w        int // 2^lgw
	len1     int // ceil(8n / lgw)
	len2     int // floor(log2(len1*(w-1)) / lgw) + 1
	wotsLen  int // len1 + len2
	csumLen  int // ceil(len2*lgw / 8): bytes of the encoded WOTS+ checksum
	csumShft uint

	mdLen   int // ceil(k*a / 8): bytes of the digest used by FORS
	treeLen int // ceil((h - h/d) / 8): bytes of the digest giving idx_tree
	leafLen int // ceil(h / 8d): bytes of the digest giving idx_leaf

	treeBits uint // h - h/d
	leafBits uint // h/d

	forsSigLen int // k*(1+a)*n
	xmssSigLen int // (wotsLen + h')*n
	sigLen     int // (1 + k(1+a) + h + d*len) * n
	pkLen      int // 2n
}

func ceilDiv(x, y int) int { return (x + y - 1) / y }

// floorLog2 returns floor(log2(x)) for x >= 1.
func floorLog2(x int) int {
	r := 0
	for x > 1 {
		x >>= 1
		r++
	}
	return r
}

func newParams(name string, n, h, d, hp, a, k, lgw, m int) *params {
	p := &params{name: name, n: n, h: h, d: d, hp: hp, a: a, k: k, lgw: lgw, m: m}
	p.w = 1 << uint(lgw)
	p.len1 = ceilDiv(8*n, lgw)
	// floor(log2(x)/lgw) == floor(floor(log2(x))/lgw) because lgw is an integer.
	p.len2 = floorLog2(p.len1*(p.w-1))/lgw + 1
	p.wotsLen = p.len1 + p.len2
	p.csumLen = ceilDiv(p.len2*lgw, 8)
	p.csumShft = uint((8 - ((p.len2 * lgw) % 8)) % 8)

	p.treeBits = uint(h - h/d)
	p.leafBits = uint(h / d)
	p.mdLen = ceilDiv(k*a, 8)
	p.treeLen = ceilDiv(h-h/d, 8)
	p.leafLen = ceilDiv(h, 8*d)

	p.forsSigLen = k * (1 + a) * n
	p.xmssSigLen = (p.wotsLen + hp) * n
	p.sigLen = (1 + k*(1+a) + h + d*p.wotsLen) * n
	p.pkLen = 2 * n

	if hp*d != h || p.mdLen+p.treeLen+p.leafLen > m || p.treeBits > 64 || n != 16 || lgw > 8 {
		panic("slhdsa: unsupported parameter set " + name)
	}
	return p
}

// SLH-DSA-SHA2-128s (FIPS 205, Table 2).
var sha2128s = newParams("SLH-DSA-SHA2-128s", 16, 63, 7, 9, 12, 14, 4, 30)

// SLH-DSA-SHA2-128f (FIPS 205, Table 2).
var sha2128f = newParams("SLH-DSA-SHA2-128f", 16, 66, 22, 3, 6, 33, 4, 34)
