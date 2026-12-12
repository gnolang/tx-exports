package slhdsa

import "crypto/sha256"

// chain is the WOTS+ chaining function (FIPS 205, Algorithm 5). It applies F
// s times to the n-byte value x, starting at chain position i, in place.
// ADRS must already hold the layer, tree, key pair and chain address.
//
// This is where nearly all verification time goes, so instead of calling
// thash for every step it lays out the F input once and then, per step,
// only rewrites the hash address bytes (ADRS.setHashAddress(j)) and the
// running value inside the scratch buffer. The result is identical to
//
//	for j := i; j < i+s; j++ {
//		adrs.setHashAddress(uint32(j))
//		v.thash(adrs, x, nil, x)
//	}
//
// which TestChainMatchesAlgorithm5 checks.
func (v *verifier) chain(x []byte, i, s int, adrs *adrsC) {
	if s <= 0 {
		return
	}
	n := v.p.n
	buf := v.buf
	// j < w <= 256 (newParams enforces lg_w <= 8), so toByte(j, 4) is
	// 0x00 0x00 0x00 j: the three high bytes are set once here and only
	// the last byte changes per step.
	adrs.setHashAddress(0)
	copy(buf[thashOffset:], adrs[:])
	msgOff := thashOffset + len(adrs)
	tmp := buf[msgOff : msgOff+n]
	copy(tmp, x)
	in := buf[:msgOff+n]
	const hashAddrLow = thashOffset + 21 // ADRSc[21], low byte of the hash address
	for j := i; j < i+s; j++ {
		buf[hashAddrLow] = byte(j)
		sum := sha256.Sum256(in)
		copy(tmp, sum[:n])
	}
	copy(x, tmp)
	adrs.setHashAddress(uint32(i + s - 1)) // leave ADRS as Algorithm 5 does
}

// wotsPkFromSig is wots_pkFromSig (FIPS 205, Algorithm 8). sig is the
// len*n-byte WOTS+ signature and msg the n-byte signed value. The result is
// written to out (n bytes). adrs is modified (its chain and hash address).
func (v *verifier) wotsPkFromSig(sig, msg []byte, adrs *adrsC, out []byte) {
	p := v.p
	n := p.n
	w := p.w
	digits := v.base

	// Lines 1-7: message and checksum in base w.
	base2b(msg, uint(p.lgw), p.len1, digits)
	csum := 0
	for i := 0; i < p.len1; i++ {
		csum += w - 1 - digits[i]
	}
	csum <<= p.csumShft
	var csumBytes [8]byte // toByte(csum, csumLen); csumLen <= 8
	c := csum
	for i := p.csumLen - 1; i >= 0; i-- {
		csumBytes[i] = byte(c)
		c >>= 8
	}
	base2b(csumBytes[:p.csumLen], uint(p.lgw), p.len2, digits[p.len1:])

	// Lines 8-11: complete each chain. The signature value is copied into
	// tmp first so the caller's signature is never modified.
	tmp := v.tmp[:p.wotsLen*n]
	copy(tmp, sig[:p.wotsLen*n])
	for i := 0; i < p.wotsLen; i++ {
		adrs.setChainAddress(uint32(i))
		v.chain(tmp[i*n:(i+1)*n], digits[i], w-1-digits[i], adrs)
	}

	// Lines 12-15: compress with T_len.
	var wotspkADRS adrsC
	wotspkADRS = *adrs
	wotspkADRS.setTypeAndClear(addrWotsPK)
	wotspkADRS.setKeyPairAddress(adrs.getKeyPairAddress())
	v.thash(&wotspkADRS, tmp, nil, out)
}

// xmssPkFromSig is xmss_pkFromSig (FIPS 205, Algorithm 11). sigXMSS is the
// (len+h')*n-byte XMSS signature; msg is the n-byte signed value. adrs must
// hold the layer and tree address. The root is written to v.node, which may
// also be msg.
func (v *verifier) xmssPkFromSig(idx uint32, sigXMSS, msg []byte, adrs *adrsC) {
	p := v.p
	n := p.n

	// Lines 1-5.
	adrs.setTypeAndClear(addrWotsHash)
	adrs.setKeyPairAddress(idx)
	wotsSig := sigXMSS[:p.wotsLen*n]
	auth := sigXMSS[p.wotsLen*n : (p.wotsLen+p.hp)*n]
	v.wotsPkFromSig(wotsSig, msg, adrs, v.node)

	// Lines 6-18.
	adrs.setTypeAndClear(addrTree)
	adrs.setTreeIndex(idx)
	v.climb(v.node, auth, p.hp, idx, adrs)
}

// htVerify is ht_verify (FIPS 205, Algorithm 13).
func (v *verifier) htVerify(msg, sigHT []byte, idxTree uint64, idxLeaf uint32, pkRoot []byte) bool {
	p := v.p
	var adrs adrsC // toByte(0, 32), compressed
	adrs.setTreeAddress(idxTree)
	v.xmssPkFromSig(idxLeaf, sigHT[:p.xmssSigLen], msg, &adrs)
	for j := 1; j < p.d; j++ {
		idxLeaf = uint32(idxTree & ((uint64(1) << uint(p.hp)) - 1))
		idxTree >>= uint(p.hp)
		adrs.setLayerAddress(uint32(j))
		adrs.setTreeAddress(idxTree)
		v.xmssPkFromSig(idxLeaf, sigHT[j*p.xmssSigLen:(j+1)*p.xmssSigLen], v.node, &adrs)
	}
	return bytesEqual(v.node, pkRoot)
}

// forsPkFromSig is fors_pkFromSig (FIPS 205, Algorithm 17). adrs must hold
// the tree address, type FORS_TREE and the key pair address. The returned
// FORS public key is a fresh n-byte slice.
func (v *verifier) forsPkFromSig(sigFors, md []byte, adrs *adrsC) []byte {
	p := v.p
	n := p.n
	a := p.a
	indices := v.base[:p.k]
	base2b(md, uint(a), p.k, indices)

	roots := v.tmp[:p.k*n]
	for i := 0; i < p.k; i++ {
		off := i * (a + 1) * n
		sk := sigFors[off : off+n]
		auth := sigFors[off+n : off+(a+1)*n]
		node := roots[i*n : (i+1)*n]

		// Lines 4-6: leaf.
		adrs.setTreeHeight(0)
		adrs.setTreeIndex(uint32(i)<<uint(a) + uint32(indices[i]))
		v.thash(adrs, sk, nil, node)

		// Lines 8-18: climb to the root of tree i.
		v.climb(node, auth, a, uint32(indices[i]), adrs)
	}

	// Lines 21-24: compress the k roots with T_k.
	var forspkADRS adrsC
	forspkADRS = *adrs
	forspkADRS.setTypeAndClear(addrForsRoots)
	forspkADRS.setKeyPairAddress(adrs.getKeyPairAddress())
	pk := make([]byte, n)
	v.thash(&forspkADRS, roots, nil, pk)
	return pk
}

// climb computes a Merkle root from a node and its authentication path. It
// is the shared loop of xmss_pkFromSig (Algorithm 11, lines 8-18) and
// fors_pkFromSig (Algorithm 17, lines 8-18):
//
//	for j := 0; j < height; j++ {
//		ADRS.setTreeHeight(j + 1)
//		if floor(idx / 2^j) is even {
//			ADRS.setTreeIndex(ADRS.getTreeIndex() / 2)
//			node = H(PK.seed, ADRS, node || auth[j])
//		} else {
//			ADRS.setTreeIndex((ADRS.getTreeIndex() - 1) / 2)
//			node = H(PK.seed, ADRS, auth[j] || node)
//		}
//	}
//
// node (n bytes) is updated in place; adrs must already hold the type and
// the tree index of the starting node, and ends as the loop leaves it. As
// in chain, the address and the two H inputs are written straight into the
// scratch buffer; TestClimbMatchesSpec compares it with the loop above.
func (v *verifier) climb(node, auth []byte, height int, idx uint32, adrs *adrsC) {
	n := v.p.n
	buf := v.buf
	copy(buf[thashOffset:], adrs[:])
	msgOff := thashOffset + len(adrs)
	left := buf[msgOff : msgOff+n]
	right := buf[msgOff+n : msgOff+2*n]
	in := buf[:msgOff+2*n]
	const treeHeight = thashOffset + 14 // ADRSc[14:18]
	const treeIndex = thashOffset + 18  // ADRSc[18:22]
	ti := adrs.getTreeIndex()
	for j := 0; j < height; j++ {
		th := uint32(j + 1)
		buf[treeHeight] = byte(th >> 24)
		buf[treeHeight+1] = byte(th >> 16)
		buf[treeHeight+2] = byte(th >> 8)
		buf[treeHeight+3] = byte(th)
		authJ := auth[j*n : (j+1)*n]
		if (idx>>uint(j))&1 == 0 {
			ti = ti / 2
			copy(left, node)
			copy(right, authJ)
		} else {
			ti = (ti - 1) / 2
			copy(left, authJ)
			copy(right, node)
		}
		buf[treeIndex] = byte(ti >> 24)
		buf[treeIndex+1] = byte(ti >> 16)
		buf[treeIndex+2] = byte(ti >> 8)
		buf[treeIndex+3] = byte(ti)
		sum := sha256.Sum256(in)
		copy(node, sum[:n])
	}
	if height > 0 {
		adrs.setTreeHeight(uint32(height))
		adrs.setTreeIndex(ti)
	}
}

// bytesEqual reports whether a and b hold the same bytes. Verification only
// handles public data, so this need not be constant time.
func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
