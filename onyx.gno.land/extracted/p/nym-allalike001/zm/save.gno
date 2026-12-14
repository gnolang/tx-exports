package zm

import "errors"

// A snapshot is a header, the stack, and the dynamic memory that no longer
// matches the story. Numbers take three bytes, enough for any address.
const snapHead = 29

// Save returns everything needed to continue from here: about 500 bytes in
// the middle of Zork. Two machines in the same position, playing the same
// story, give the same string however they got there.
func (m *Machine) Save() string {
	b := make([]byte, 0, 1024)
	b = put(b, m.pc)
	b = put(b, m.sp)
	b = put(b, m.fp)
	b = put(b, m.rdText)
	b = put(b, m.rdParse)
	b = put(b, m.rdStore+1)
	b = put(b, m.step<<10|m.count)
	mute := byte(0)
	if m.mute {
		mute = 1
	}
	b = append(b, byte(m.status), byte(len(m.upper)), byte(m.win), mute)
	b = append(b, byte(m.rng>>24), byte(m.rng>>16), byte(m.rng>>8), byte(m.rng))
	for i := 0; i < m.sp; i++ {
		b = put(b, m.stk[i]+1) // a stack slot can hold -1
	}
	return string(m.diff(b))
}

// Restore puts the machine in a position Save returned. The machine must have
// been made from the same story. Undo history is not part of a position.
func (m *Machine) Restore(s string) error {
	if len(s) < snapHead {
		return errors.New("zm: not a snapshot")
	}
	sp := take(s, 3)
	at := snapHead + 3*sp
	if len(s) < at || sp > 1<<16 {
		return errors.New("zm: not a snapshot")
	}
	m.pc, m.sp, m.fp = take(s, 0), sp, take(s, 6)
	m.rdText, m.rdParse, m.rdStore = take(s, 9), take(s, 12), take(s, 15)-1
	m.step, m.count = take(s, 18)>>10, take(s, 18)&1023
	m.status = Status(s[21])
	m.split(int(s[22]))
	m.win = int(s[23])
	m.mute = s[24] == 1
	m.rng = uint32(s[25])<<24 | uint32(s[26])<<16 | uint32(s[27])<<8 | uint32(s[28])
	for len(m.stk) < sp+256 {
		m.stk = make([]int, 2*len(m.stk))
	}
	for i := 0; i < sp; i++ {
		m.stk[i] = take(s, snapHead+3*i) - 1
	}
	copy(m.mem, m.orig[:m.static])
	for p := 0; at+3 <= len(s); {
		p += int(s[at])<<8 | int(s[at+1])
		n := int(s[at+2])
		at += 3
		if at+n > len(s) || p+n > m.static {
			return errors.New("zm: snapshot of another story")
		}
		copy(m.mem[p:p+n], s[at:at+n])
		p += n
		at += n
	}
	return nil
}

func put(b []byte, v int) []byte {
	return append(b, byte(v>>16), byte(v>>8), byte(v))
}

func take(s string, i int) int {
	return int(s[i])<<16 | int(s[i+1])<<8 | int(s[i+2])
}

// diff appends every run of dynamic memory that changed: how far it is from
// the previous run, its length, its bytes. Most of memory never changes, and
// comparing two strings is one VM operation whatever their length, so whole
// blocks are skipped first.
func (m *Machine) diff(out []byte) []byte {
	const block = 64
	cur, old := m.mem, m.orig
	last := 0
	for i := 0; i < m.static; {
		e := i + block
		if e > m.static {
			e = m.static
		}
		if string(cur[i:e]) == string(old[i:e]) {
			i = e
			continue
		}
		for i < e {
			if cur[i] == old[i] {
				i++
				continue
			}
			j := i + 1
			for j < m.static && j-i < 255 && cur[j] != old[j] {
				j++
			}
			out = append(out, byte((i-last)>>8), byte(i-last), byte(j-i))
			out = append(out, cur[i:j]...)
			last = j
			i = j
		}
	}
	return out
}
