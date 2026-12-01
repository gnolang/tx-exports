package btcspv

// VerifyMerkle checks that txid sits at position index in a block whose
// Merkle root is root. siblings are the proof hashes from leaf to root, in
// internal byte order.
//
// Callers must also reject 64-byte transactions before trusting a proof:
// a 64-byte transaction can be confused with an inner Merkle node
// (CVE-2017-12842).
func VerifyMerkle(txid Hash, root Hash, siblings []Hash, index uint32) bool {
	if len(siblings) > 32 {
		return false
	}
	if len(siblings) < 32 && index>>uint(len(siblings)) != 0 {
		return false // index points outside a tree of this depth
	}
	cur := txid
	buf := make([]byte, 64)
	for _, s := range siblings {
		if index&1 == 0 {
			copy(buf[:32], cur[:])
			copy(buf[32:], s[:])
		} else {
			if s == cur {
				return false // a right node is never a duplicate of its left sibling (CVE-2012-2459)
			}
			copy(buf[:32], s[:])
			copy(buf[32:], cur[:])
		}
		cur = DoubleSHA256(buf)
		index >>= 1
	}
	return cur == root
}
