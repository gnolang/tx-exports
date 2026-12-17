package zm

import "strconv"

// The opcodes here run a few times a turn at most. Each function returns what
// the run loop needs to finish the instruction: a value, a condition and an
// act.

// rareLong runs two-operand opcodes.
func (m *Machine) rareLong(op, a, b int) (int, int) {
	switch op {
	case 0x0e: // insert_obj
		m.insert(a, b)
	case 0x0b: // set_attr
		at, bit := m.attr(a, b)
		m.putByte(at, int(m.mem[at])|bit)
	case 0x0c: // clear_attr
		at, bit := m.attr(a, b)
		m.putByte(at, int(m.mem[at])&^bit)
	case 0x08: // or
		return a | b, actStore
	case 0x13: // get_next_prop
		return m.nextProp(a, b), actStore
	case 0x17, 0x18: // div, mod
		if b == 0 {
			fail("division by zero")
		}
		if op == 0x17 {
			return Signed(a) / Signed(b) & 0xffff, actStore
		}
		return Signed(a) % Signed(b) & 0xffff, actStore
	case 0x1b: // set_colour
	case 0x1c: // throw a, unwinding to the frame catch called b
		f := m.fp
		for f > b {
			f = m.stk[f-3]
		}
		if f != b || b == 0 {
			fail("throw to a routine that has returned")
		}
		m.fp = f
		return a, actReturn
	default:
		fail("illegal opcode " + strconv.Itoa(op))
	}
	return 0, actNext
}

// rareShort runs opcodes without operands.
func (m *Machine) rareShort(op int) (int, bool, int) {
	switch op {
	case 0xb4, 0xbc: // nop, show_status
	case 0xb5, 0xb6: // save and restore to disk: there is no disk
		if m.ver == 3 {
			return 0, false, actBranch
		}
		return 0, false, actStore
	case 0xb7: // restart
		keep := int(m.mem[0x11]) & 3
		m.reset()
		m.mem[0x11] = byte(int(m.mem[0x11])&^3 | keep)
	case 0xb9: // pop, which version 5 turned into catch
		if m.ver >= 5 {
			return m.fp, false, actStore
		}
		m.pop()
	case 0xba: // quit
		m.status = Halted
		return 0, false, actStop
	case 0xbd, 0xbf: // verify, piracy
		return 0, true, actBranch
	case 0xbe:
		if m.ver >= 5 {
			return m.rareExt()
		}
		fail("illegal opcode 190")
	}
	return 0, false, actNext
}

// rareExt runs the extended opcodes of version 5.
func (m *Machine) rareExt() (int, bool, int) {
	op, t := int(m.mem[m.pc]), int(m.mem[m.pc+1])
	m.pc += 2
	var v [4]int
	for i := 0; i < 4 && t&0xc0 != 0xc0; i++ {
		v[i] = m.operand(t >> 6)
		t = t << 2 & 0xff
	}
	a, b := v[0], Signed(v[1])
	switch op {
	case 0x02, 0x03: // log_shift, art_shift
		if op == 3 {
			a = Signed(a)
		}
		if b < 0 {
			return a >> uint(-b) & 0xffff, false, actStore
		}
		return a << uint(b) & 0xffff, false, actStore
	case 0x09: // save_undo
		// The snapshot stops before the byte that names the result, so
		// restore_undo can answer 2 where save_undo answered 1.
		if len(m.undo) == maxUndo {
			copy(m.undo, m.undo[1:])
			m.undo = m.undo[:maxUndo-1]
		}
		m.undo = append(m.undo, m.Save())
		return 1, false, actStore
	case 0x0a: // restore_undo
		n := len(m.undo) - 1
		if n < 0 {
			return 0, false, actStore
		}
		u := m.undo[n]
		m.undo = m.undo[:n]
		rng, step, count := m.rng, m.step, m.count
		m.Restore(u)
		m.rng, m.step, m.count = rng, step, count
		return 2, false, actStore
	case 0x0b: // print_unicode
		m.putRune(a)
	case 0x0c: // check_unicode
		return 1, false, actStore
	case 0x00, 0x01, 0x04: // save, restore, set_font
		return 0, false, actStore
	case 0x0d: // set_true_colour
	default:
		fail("illegal extended opcode " + strconv.Itoa(op))
	}
	return 0, false, actNext
}

// maxUndo is how many turns UNDO can take back within one Run of the chain.
const maxUndo = 8

// rareVar runs variable-operand opcodes.
func (m *Machine) rareVar(op, a, b, c, d, n int) (int, bool, int) {
	switch op {
	case 0xe4: // read
		m.rdText, m.rdParse, m.rdStore = a, 0, -1
		if n > 1 {
			m.rdParse = b
		}
		if m.ver >= 5 {
			m.rdStore = int(m.mem[m.pc])
			m.pc++
		}
		m.status = NeedLine
		return 0, false, actStop
	case 0xe7: // random
		return m.random(Signed(a)), false, actStore
	case 0xe9: // pull
		m.poke(a, m.pop())
	case 0xf6: // read_char
		m.rdStore = int(m.mem[m.pc])
		m.pc++
		m.status = NeedChar
		return 0, false, actStop
	case 0xf7: // scan_table
		if n < 4 {
			d = 0x82
		}
		at := m.scan(a, b, c, d)
		m.set(int(m.mem[m.pc]), at)
		m.pc++
		return 0, at != 0, actBranch
	case 0xf8: // not
		return a ^ 0xffff, false, actStore
	case 0xfb: // tokenise
		if n < 3 || c == 0 {
			c = m.dict
		}
		m.tokenise(a, b, c, n > 3 && d != 0)
	case 0xfc: // encode_text
		z := m.encode(string(m.mem[a+c : a+c+b]))
		for i := 0; i < 6; i++ {
			m.putByte(d+i, int(z[i]))
		}
	case 0xfd: // copy_table
		m.copyTable(a, b, Signed(c))
	case 0xea: // split_window
		m.split(a)
	case 0xeb: // set_window
		m.win, m.row, m.col = a, 0, 0
	case 0xed: // erase_window
		m.erase(Signed(a))
	case 0xee: // erase_line
		if m.win == 1 && m.row < len(m.upper) && m.col < len(m.upper[m.row]) {
			m.upper[m.row] = m.upper[m.row][:m.col]
		}
	case 0xef: // set_cursor
		if m.win == 1 {
			m.row, m.col = a-1, b-1
		}
	case 0xf0: // get_cursor
		m.putWord(a, m.row+1)
		m.putWord(a+2, m.col+1)
	case 0xf3: // output_stream
		m.stream(Signed(a), b)
	case 0xfe: // print_table
		if n < 3 {
			c = 1
		}
		if n < 4 {
			d = 0
		}
		m.printTable(a, b, c, d)
	case 0xf1, 0xf2, 0xf4, 0xf5: // style, buffering, input stream, sound
	default:
		fail("illegal opcode " + strconv.Itoa(op))
	}
	return 0, false, actNext
}

// random draws from 1 to r. Zero reseeds, and a negative r selects a
// predictable sequence. The generator and all of its quirks are Frotz's.
func (m *Machine) random(r int) int {
	if r <= 0 {
		m.step, m.count = 0, 0
		if r == 0 {
			m.rng = m.seed
		} else if r > -1000 {
			m.step = -r
		} else {
			m.rng = uint32(-r)
		}
		return 0
	}
	if m.step != 0 {
		v := m.count
		m.count++
		if m.count == m.step {
			m.count = 0
		}
		return v%r + 1
	}
	m.rng = m.rng*0x015a4e35 + 1
	return int(m.rng>>16&0x7fff)%r + 1
}

// scan looks for x in the n entries at address at. The low seven bits of form
// are the entry size; the top bit says whether x is a word.
func (m *Machine) scan(x, at, n, form int) int {
	for ; n > 0; n-- {
		v := int(m.mem[at])
		if form&0x80 != 0 {
			v = v<<8 | int(m.mem[at+1])
		}
		if v == x {
			return at
		}
		at += form & 0x7f
	}
	return 0
}

// copyTable copies n bytes from a to b, or clears them when b is 0. A
// negative n copies forwards even if that overwrites the source.
func (m *Machine) copyTable(a, b, n int) {
	if b == 0 {
		for i := 0; i < n; i++ {
			m.putByte(a+i, 0)
		}
		return
	}
	if n < 0 {
		for i := 0; i < -n; i++ {
			m.putByte(b+i, int(m.mem[a+i]))
		}
		return
	}
	if b+n > m.static {
		fail("write to static memory")
	}
	copy(m.mem[b:b+n], m.mem[a:a+n])
}
