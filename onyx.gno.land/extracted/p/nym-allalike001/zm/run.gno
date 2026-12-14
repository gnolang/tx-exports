package zm

import "strconv"

// What is left to do once an opcode has computed its result in a or ok.
const (
	actNext   = iota
	actStore  // put a in the variable named by the next byte
	actBranch // jump if ok matches the branch bytes
	actReturn // return a from the routine
	actStop   // leave Run; the status says why
)

// Run plays until the story wants input, ends, or has taken budget backward
// jumps, calls and restarts. No story can loop without doing one of them, so
// the budget bounds the work of any story, including one written to never
// stop.
func (m *Machine) Run(budget int) (st Status) {
	if m.status != Running && m.status != Budget {
		return m.status
	}
	defer func() {
		if m.status == Failed {
			st = Failed
		}
	}()
	defer m.recover()
	m.status = Running
	m.loop(budget)
	return m.status
}

// recover turns a panic of the story's making into the Failed status.
func (m *Machine) recover() {
	if r := recover(); r != nil {
		m.status = Failed
		m.err = "zm: illegal memory access"
		if s, ok := r.(string); ok {
			m.err = s
		}
	}
}

// loop is the interpreter proper. Its shape follows GnoVM prices, measured in
// docs/gas.md: an if costs about as much as three additions, a method call
// five times that, and reading a struct field twice as much as a local. So
// registers live in locals, operands are decoded in place, cases are sorted
// by how often stories use them, and only rare opcodes leave the function.
func (m *Machine) loop(budget int) {
	mem, stk := m.mem, m.stk
	glob := m.glob - 32 // global v is at glob+2*v
	objs, static, ver := m.objs, m.static, m.ver
	pc, sp, fp := m.pc, m.sp, m.fp
	left := budget
	act := actNext
	var op, a, b, c, d, n, t, v int
	var ok bool
	for act != actStop {
		op = int(mem[pc])
		act = actNext
		if op < 0x80 {
			// Long form: two operands, each a byte or a variable.
			a, b = int(mem[pc+1]), int(mem[pc+2])
			pc += 3
			if op > 0x3f {
				if a > 15 {
					a += a + glob
					a = int(mem[a])<<8 | int(mem[a+1])
				} else if a > 0 {
					a = stk[fp+a]
				} else {
					sp--
					a = stk[sp]
				}
				if op > 0x5f {
					if b > 15 {
						b += b + glob
						b = int(mem[b])<<8 | int(mem[b+1])
					} else if b > 0 {
						b = stk[fp+b]
					} else {
						sp--
						b = stk[sp]
					}
				}
			} else if op > 0x1f {
				if b > 15 {
					b += b + glob
					b = int(mem[b])<<8 | int(mem[b+1])
				} else if b > 0 {
					b = stk[fp+b]
				} else {
					sp--
					b = stk[sp]
				}
			}
			n = 2
			op &= 0x1f
		} else if op > 0xbf {
			// Variable form: a byte of operand types, then the operands.
			if op > 0xe9 && (op == 0xec || op == 0xfa) {
				m.pc, m.sp, m.fp = pc, sp, fp
				a, b, c, d, n = m.longOperands()
				pc, sp = m.pc, m.sp
			} else {
				t = int(mem[pc+1])
				pc += 2
				n = 0
				if t < 0xc0 {
					a = int(mem[pc])
					pc++
					if t > 0x7f {
						if a > 15 {
							a += a + glob
							a = int(mem[a])<<8 | int(mem[a+1])
						} else if a > 0 {
							a = stk[fp+a]
						} else {
							sp--
							a = stk[sp]
						}
					} else if t < 0x40 {
						a = a<<8 | int(mem[pc])
						pc++
					}
					n = 1
					t &= 0x3f
					if t < 0x30 {
						b = int(mem[pc])
						pc++
						if t > 0x1f {
							if b > 15 {
								b += b + glob
								b = int(mem[b])<<8 | int(mem[b+1])
							} else if b > 0 {
								b = stk[fp+b]
							} else {
								sp--
								b = stk[sp]
							}
						} else if t < 0x10 {
							b = b<<8 | int(mem[pc])
							pc++
						}
						n = 2
						t &= 0x0f
						if t < 0x0c {
							c = int(mem[pc])
							pc++
							if t > 0x07 {
								if c > 15 {
									c += c + glob
									c = int(mem[c])<<8 | int(mem[c+1])
								} else if c > 0 {
									c = stk[fp+c]
								} else {
									sp--
									c = stk[sp]
								}
							} else if t < 0x04 {
								c = c<<8 | int(mem[pc])
								pc++
							}
							n = 3
							t &= 0x03
							if t < 0x03 {
								d = int(mem[pc])
								pc++
								if t == 0 {
									d = d<<8 | int(mem[pc])
									pc++
								} else if t == 2 {
									m.sp, m.fp = sp, fp
									d = m.get(d)
									sp = m.sp
								}
								n = 4
							}
						}
					}
				}
			}
			if op < 0xe0 {
				op &= 0x1f
			} else {
				switch op {
				case 0xe2: // storeb
					a = (a + b) & 0xffff
					if a >= static {
						fail("write to static memory")
					}
					mem[a] = byte(c)
				case 0xe0, 0xf9, 0xec, 0xfa: // call_vs, call_vn, call_vs2, call_vn2
					v = -1
					if op < 0xf0 {
						v = int(mem[pc])
						pc++
					}
					m.pc, m.sp, m.fp = pc, sp, fp
					m.call(a, v, n, b, c, d)
					pc, sp, fp, stk = m.pc, m.sp, m.fp, m.stk
					left--
					if left < 0 {
						act = actStop
					}
				case 0xe1: // storew
					a = (a + b + b) & 0xffff
					if a+1 >= static {
						fail("write to static memory")
					}
					mem[a], mem[a+1] = byte(c>>8), byte(c)
				case 0xe3: // put_prop
					m.putProp(a, b, c)
				case 0xe8: // push
					stk[sp] = a
					sp++
				case 0xe5: // print_char
					m.putc(a)
				case 0xe6: // print_num
					m.print(strconv.Itoa(Signed(a)))
				case 0xff: // check_arg_count
					ok = a <= stk[fp]
					act = actBranch
				default:
					m.pc, m.sp, m.fp = pc, sp, fp
					a, ok, act = m.rareVar(op, a, b, c, d, n)
					pc, sp = m.pc, m.sp
				}
				op = 0xff
			}
		} else if op < 0xb0 {
			// Short form: one operand.
			if op > 0x9f {
				a = int(mem[pc+1])
				pc += 2
				if a > 15 {
					a += a + glob
					a = int(mem[a])<<8 | int(mem[a+1])
				} else if a > 0 {
					a = stk[fp+a]
				} else {
					sp--
					a = stk[sp]
				}
			} else if op < 0x90 {
				a = int(mem[pc+1])<<8 | int(mem[pc+2])
				pc += 3
			} else {
				a = int(mem[pc+1])
				pc += 2
			}
			switch op & 0x0f {
			case 0x0: // jz
				ok = a == 0
				act = actBranch
			case 0xc: // jump
				if a > 0x7fff {
					a -= 0x10000
					left--
					if left < 0 {
						act = actStop
					}
				}
				pc += a - 2
			case 0xb: // ret
				act = actReturn
			case 0x1, 0x2: // get_sibling, get_child
				a = m.rel(a, op&3)
				m.sp, m.fp = sp, fp
				m.set(int(mem[pc]), a)
				sp = m.sp
				pc++
				ok = a != 0
				act = actBranch
			case 0x3: // get_parent
				a = m.rel(a, 0)
				act = actStore
			case 0x4: // get_prop_len
				a = m.propLen(a)
				act = actStore
			case 0xd: // print_paddr
				m.printZ(a*m.pack + m.sOff)
			case 0xa: // print_obj
				m.print(m.ObjectName(a))
			case 0x5, 0x6: // inc, dec
				m.sp, m.fp = sp, fp
				v = 1
				if op&2 != 0 {
					v = -1
				}
				m.poke(a, m.peek(a)+v)
			case 0xe: // load
				m.sp, m.fp = sp, fp
				a = m.peek(a)
				act = actStore
			case 0x7: // print_addr
				m.printZ(a)
			case 0x9: // remove_obj
				m.remove(a)
			default: // call_1s; not, which version 5 turned into call_1n
				if ver < 5 && op&0x0f == 0x0f {
					a = a ^ 0xffff
					act = actStore
				} else {
					v = -1
					if op&0x0f == 8 {
						v = int(mem[pc])
						pc++
					}
					m.pc, m.sp, m.fp = pc, sp, fp
					m.call(a, v, 1, 0, 0, 0)
					pc, sp, fp, stk = m.pc, m.sp, m.fp, m.stk
					left--
					if left < 0 {
						act = actStop
					}
				}
			}
			op = 0xff
		} else {
			// Short form: no operand.
			pc++
			switch op {
			case 0xb0, 0xb1: // rtrue, rfalse
				a = 0xb1 - op
				act = actReturn
			case 0xb2: // print
				pc = m.printZ(pc)
			case 0xbb: // new_line
				m.putc('\n')
			case 0xb8: // ret_popped
				sp--
				a = stk[sp]
				act = actReturn
			case 0xb3: // print_ret
				m.printZ(pc)
				m.putc('\n')
				a = 1
				act = actReturn
			default:
				m.pc, m.sp, m.fp = pc, sp, fp
				a, ok, act = m.rareShort(op)
				pc, sp, fp, stk = m.pc, m.sp, m.fp, m.stk
				if op == 0xb7 { // restart goes back, so it counts as a jump
					left--
					if left < 0 {
						act = actStop
					}
				}
			}
			op = 0xff
		}

		if op < 0x20 {
			switch op {
			case 0x10: // loadb
				a = int(mem[(a+b)&0xffff])
				act = actStore
			case 0x01: // je
				ok = a == b
				if n > 2 {
					ok = ok || a == c || (n > 3 && a == d)
				} else if n < 2 {
					ok = false
				}
				act = actBranch
			case 0x14: // add
				a = (a + b) & 0xffff
				act = actStore
			case 0x0f: // loadw
				a = (a + b + b) & 0xffff
				a = int(mem[a])<<8 | int(mem[a+1])
				act = actStore
			case 0x0a: // test_attr
				if ver == 3 {
					a = objs + a*9 + b>>3
				} else {
					a = objs + a*14 + b>>3
				}
				ok = int(mem[a])<<uint(b&7)&0x80 != 0
				act = actBranch
			case 0x0d: // store
				if a > 0 && a < 16 {
					stk[fp+a] = b
				} else {
					m.sp, m.fp = sp, fp
					m.poke(a, b)
				}
			case 0x04, 0x05: // dec_chk, inc_chk
				m.sp, m.fp = sp, fp
				v = 1
				if op == 4 {
					v = -1
				}
				v = (m.peek(a) + v) & 0xffff
				m.poke(a, v)
				if v > 0x7fff {
					v -= 0x10000
				}
				if b > 0x7fff {
					b -= 0x10000
				}
				ok = op == 4 && v < b || op == 5 && v > b
				act = actBranch
			case 0x02, 0x03: // jl, jg
				if a > 0x7fff {
					a -= 0x10000
				}
				if b > 0x7fff {
					b -= 0x10000
				}
				ok = op == 2 && a < b || op == 3 && a > b
				act = actBranch
			case 0x16: // mul
				a = Signed(a) * Signed(b) & 0xffff
				act = actStore
			case 0x12: // get_prop_addr
				a, _ = m.findProp(a, b)
				act = actStore
			case 0x11: // get_prop
				a = m.getProp(a, b)
				act = actStore
			case 0x15: // sub
				a = (a - b) & 0xffff
				act = actStore
			case 0x06: // jin
				ok = m.rel(a, 0) == b
				act = actBranch
			case 0x09: // and
				a &= b
				act = actStore
			case 0x07: // test
				ok = a&b == b
				act = actBranch
			case 0x19, 0x1a: // call_2s, call_2n
				v = -1
				if op == 0x19 {
					v = int(mem[pc])
					pc++
				}
				m.pc, m.sp, m.fp = pc, sp, fp
				m.call(a, v, n, b, 0, 0)
				pc, sp, fp, stk = m.pc, m.sp, m.fp, m.stk
				left--
				if left < 0 {
					act = actStop
				}
			default:
				m.fp = fp
				a, act = m.rareLong(op, a, b)
				fp = m.fp
			}
		}

		if act == actStore {
			v = int(mem[pc])
			pc++
		} else if act == actBranch {
			v = int(mem[pc])
			pc++
			t = v & 0x3f
			if v&0x40 == 0 {
				t = t<<8 | int(mem[pc])
				pc++
				if t > 0x1fff {
					t -= 0x4000
				}
			}
			if ok != (v > 0x7f) {
				continue
			}
			if t > 1 {
				pc += t - 2
				continue
			}
			if t < 0 {
				left--
				if t == copyBack || t == stuffBack {
					left -= m.fuse(pc, fp, t)
				}
				pc += t - 2
				if left < 0 {
					act = actStop
				}
				continue
			}
			a = t
			act = actReturn
		}
		if act == actReturn {
			if fp == 0 {
				fail("return from the main routine")
			}
			sp = fp - 3
			pc = stk[fp-2]
			v = stk[fp-1]
			fp = stk[sp]
			if v < 0 {
				continue
			}
		} else if act != actStore {
			continue
		}
		if v == 0 {
			stk[sp] = a
			sp++
		} else if v < 16 {
			stk[fp+v] = a
		} else {
			v += v + glob
			mem[v], mem[v+1] = byte(a>>8), byte(a)
		}
	}
	if m.status == Running {
		m.status = Budget
	}
	m.pc, m.sp, m.fp = pc, sp, fp
	m.Jumps += budget - left
}

// call enters the routine at packed address p with n-1 arguments: b, c, d,
// then m.ext. Below its locals a frame keeps the caller's frame, the return
// address, the variable wanting the result (-1 for none) and n-1.
func (m *Machine) call(p, store, n, b, c, d int) {
	if p == 0 { // calling nothing is allowed and returns false
		if store >= 0 {
			m.set(store, 0)
		}
		return
	}
	mem, stk, sp := m.mem, m.stk, m.sp
	if sp+256 > len(stk) {
		if len(stk) > 1<<15 {
			fail("stack overflow")
		}
		stk = make([]int, 2*len(stk))
		copy(stk, m.stk)
		m.stk = stk
	}
	stk[sp], stk[sp+1], stk[sp+2], stk[sp+3] = m.fp, m.pc, store, n-1
	fp := sp + 3
	pc := p*m.pack + m.rOff
	nl := int(mem[pc])
	pc++
	if nl > 15 {
		fail("call to something that is not a routine")
	}
	if m.ver < 5 { // initial values of the locals follow
		for i := n; i <= nl; i++ {
			stk[fp+i] = int(mem[pc+2*i-2])<<8 | int(mem[pc+2*i-1])
		}
		pc += 2 * nl
	} else {
		for i := n; i <= nl; i++ {
			stk[fp+i] = 0
		}
	}
	if n > 1 {
		stk[fp+1] = b
		if n > 2 {
			stk[fp+2] = c
			if n > 3 {
				stk[fp+3] = d
				for i := 4; i < n; i++ {
					stk[fp+i] = m.ext[i-4]
				}
			}
		}
	}
	m.pc, m.sp, m.fp = pc, fp+nl+1, fp
}

// longOperands decodes the two opcodes that take up to eight operands. The
// last four go to m.ext.
func (m *Machine) longOperands() (a, b, c, d, n int) {
	t := m.word(m.pc + 1)
	m.pc += 3
	var v [8]int
	for ; n < 8 && t&0xc000 != 0xc000; n++ {
		v[n] = m.operand(t >> 14)
		t = t << 2 & 0xffff
	}
	for i := 0; i < 4; i++ {
		m.ext[i] = v[i+4]
	}
	return v[0], v[1], v[2], v[3], n
}

// operand reads one operand of type t: 0 a word, 1 a byte, 2 a variable.
func (m *Machine) operand(t int) int {
	v := int(m.mem[m.pc])
	m.pc++
	if t == 0 {
		v = v<<8 | int(m.mem[m.pc])
		m.pc++
	} else if t == 2 {
		v = m.get(v)
	}
	return v
}
