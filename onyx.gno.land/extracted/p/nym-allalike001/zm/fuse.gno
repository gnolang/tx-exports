package zm

// Infocom's parser keeps a spare copy of the player's last line so that AGAIN
// and OOPS work, and it makes that copy one byte at a time, twice a turn.
// Those two loops are half of everything Zork executes. Both end in a
// backward branch of a fixed length, so the run loop asks here only when it
// sees one, and this finishes the remaining passes with a single copy.
//
// Nothing a story can observe changes, the budget included: fuse returns the
// number of passes it skipped. TestFuse plays with and without it.
const (
	copyBack  = -12 // branch that closes the byte loop
	stuffBack = -50 // branch that closes the token loop

	// loadb L1 L3 -> sp; storeb L2 L3 sp; dec_chk L3 #0 ?~loop
	copyLoop = "\x70\x01\x03\x00\xe2\xab\x02\x03\x00\x04\x03\x00\x3f\xf4"

	// loadw and storew entry L4, then its length and position bytes;
	// L4 += 2; inc_chk L5 L3 ?~loop
	stuffLoop = "\x6f\x01\x04\x00\xe1\xab\x02\x04\x00" +
		"\x56\x04\x02\x00\x54\x00\x02\x06\x70\x01\x06\x00\xe2\xab\x02\x06\x00" +
		"\x56\x04\x02\x00\x54\x00\x03\x06\x70\x01\x06\x00\xe2\xab\x02\x06\x00" +
		"\x54\x04\x02\x04\x25\x05\x03\x3f\xce"
)

// fuse looks at the loop whose closing branch, of length back, ends at pc.
// If it is one of the two above, fuse runs all of its passes but the last and
// returns how many that was.
func (m *Machine) fuse(pc, fp, back int) int {
	mem, stk := m.mem, m.stk
	src, dst := stk[fp+1], stk[fp+2]
	if back == copyBack {
		// Passes copy bytes L3, L3-1 .. 0. Leave byte 0.
		n := stk[fp+3]
		if m.plain || n < 1 || !m.apart(src, dst, n+1) || string(mem[pc-14:pc]) != copyLoop {
			return 0
		}
		copy(mem[dst+1:dst+n+1], mem[src+1:src+n+1])
		stk[fp+3] = 0
		return n
	}
	// Passes copy the 4-byte entries at word L4 while L5 counts up to L3.
	n := stk[fp+3] - stk[fp+5]
	at := 2 * stk[fp+4]
	if m.plain || n < 1 || stk[fp+3] > 255 || !m.apart(src+at, dst+at, 4*n+4) || string(mem[pc-52:pc]) != stuffLoop {
		return 0
	}
	src += at
	dst += at
	copy(mem[dst:dst+4*n], mem[src:src+4*n])
	stk[fp+4] += 2 * n
	stk[fp+5] += n
	return n
}

// apart reports whether n bytes at src and dst are two separate regions and
// the second is writable.
func (m *Machine) apart(src, dst, n int) bool {
	return (src+n <= dst || dst+n <= src) && dst+n <= m.static && src+n <= 0x10000 && src+n <= len(m.mem)
}
