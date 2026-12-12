package slhdsa

// adrsC is the 22-byte compressed address ADRSc used by the SHA2
// parameter sets (FIPS 205, Section 11.2, Figure 18):
//
//	layer address  1 byte   [0]
//	tree address   8 bytes  [1:9]
//	type           1 byte   [9]
//	word 1         4 bytes  [10:14]  key pair address
//	word 2         4 bytes  [14:18]  chain address / tree height
//	word 3         4 bytes  [18:22]  hash address / tree index
//
// The member functions follow Table 3 of FIPS 205. Since ADRSc is
// ADRS[3] || ADRS[8:16] || ADRS[19] || ADRS[20:32], keeping the address in
// compressed form throughout is equivalent to building the full 32-byte
// ADRS and compressing it before each hash call.
type adrsC [22]byte

// Address types (FIPS 205, Section 4.2).
const (
	addrWotsHash  = 0
	addrWotsPK    = 1
	addrTree      = 2
	addrForsTree  = 3
	addrForsRoots = 4
)

func putUint32(b []byte, v uint32) {
	b[0] = byte(v >> 24)
	b[1] = byte(v >> 16)
	b[2] = byte(v >> 8)
	b[3] = byte(v)
}

func getUint32(b []byte) uint32 {
	return uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])
}

// setLayerAddress: ADRS <- toByte(l, 1) || ADRS[1:22].
func (a *adrsC) setLayerAddress(l uint32) { a[0] = byte(l) }

// setTreeAddress: ADRS <- ADRS[0:1] || toByte(t, 8) || ADRS[9:22].
func (a *adrsC) setTreeAddress(t uint64) {
	for i := 8; i >= 1; i-- {
		a[i] = byte(t)
		t >>= 8
	}
}

// setTypeAndClear: ADRS <- ADRS[0:9] || toByte(Y, 1) || toByte(0, 12).
func (a *adrsC) setTypeAndClear(y byte) {
	a[9] = y
	for i := 10; i < 22; i++ {
		a[i] = 0
	}
}

// setKeyPairAddress: ADRS <- ADRS[0:10] || toByte(i, 4) || ADRS[14:22].
func (a *adrsC) setKeyPairAddress(i uint32) { putUint32(a[10:14], i) }

// getKeyPairAddress: toInt(ADRS[10:14], 4).
func (a *adrsC) getKeyPairAddress() uint32 { return getUint32(a[10:14]) }

// setChainAddress and setTreeHeight: ADRS <- ADRS[0:14] || toByte(i, 4) || ADRS[18:22].
func (a *adrsC) setChainAddress(i uint32) { putUint32(a[14:18], i) }
func (a *adrsC) setTreeHeight(i uint32)   { putUint32(a[14:18], i) }

// setHashAddress and setTreeIndex: ADRS <- ADRS[0:18] || toByte(i, 4).
func (a *adrsC) setHashAddress(i uint32) { putUint32(a[18:22], i) }
func (a *adrsC) setTreeIndex(i uint32)   { putUint32(a[18:22], i) }

// getTreeIndex: toInt(ADRS[18:22], 4).
func (a *adrsC) getTreeIndex() uint32 { return getUint32(a[18:22]) }
