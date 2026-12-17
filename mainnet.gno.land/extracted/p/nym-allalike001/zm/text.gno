package zm

// Story text is packed three 5-bit codes to a word. Codes 6 to 31 are letters
// of the current alphabet, 4 and 5 shift to another alphabet for one letter,
// and 1 to 3 insert one of 96 abbreviations.

// maxOut is how much text one Run may print. A story that prints more in a
// single turn is talking to nobody, and the rest is dropped.
const maxOut = 1 << 16

// printZ prints the packed string at a and returns the address after it.
func (m *Machine) printZ(a int) int { return m.printText(a, false) }

// printText prints a packed string. An abbreviation may not hold another, as
// the standard says, which also stops one that holds itself.
func (m *Machine) printText(a int, inAbbr bool) int {
	mem, alpha := m.mem, m.alpha
	plain := len(m.tables) == 0 && m.win == 0 && !m.mute && len(m.out) < maxOut
	shift, abbr, wide, code := 0, 0, 0, 0
	w, z := 0, 0
	for w < 0x8000 {
		w = int(mem[a])<<8 | int(mem[a+1])
		a += 2
		for sh := 10; sh >= 0; sh -= 5 {
			z = w >> uint(sh) & 31
			if z > 5 && wide == 0 && abbr == 0 {
				if shift == 52 && z < 8 {
					if z == 6 { // the next two codes are one character
						wide = 2
					} else {
						m.putc('\n')
					}
				} else if plain {
					m.out = append(m.out, alpha[shift+z-6])
				} else {
					m.putc(int(alpha[shift+z-6]))
				}
				shift = 0
			} else if wide > 0 {
				code = code<<5 | z
				wide--
				if wide == 0 {
					m.putc(code & 0x3ff)
				}
			} else if abbr > 0 {
				z += (abbr - 1) * 32
				abbr = 0
				m.printText(2*m.word(m.abbr+2*z), true)
			} else if z == 0 {
				m.putc(' ')
				shift = 0
			} else if z > 3 {
				shift = (z - 3) * 26
			} else {
				if inAbbr {
					fail("an abbreviation inside an abbreviation")
				}
				abbr = z
				shift = 0
			}
		}
	}
	return a
}

// decode returns the packed string at a without printing it.
func (m *Machine) decode(a int) string {
	out, win, tables, mute := m.out, m.win, m.tables, m.mute
	m.out, m.win, m.tables, m.mute = nil, 0, nil, false
	m.printZ(a)
	s := string(m.out)
	m.out, m.win, m.tables, m.mute = out, win, tables, mute
	return s
}

// putc prints one character of ZSCII, the story's character set. It is ASCII
// with accented letters from 155 up.
func (m *Machine) putc(c int) {
	if c == 0 {
		return
	}
	if n := len(m.tables); n > 0 {
		// Stream 3: into memory, behind a word that counts characters.
		t := m.tables[n-1]
		used := m.word(t)
		if c == '\n' {
			c = 13
		}
		m.putByte(t+2+used, c)
		m.putWord(t, used+1)
		return
	}
	if c == 13 {
		c = '\n'
	}
	if c == '\n' || (c > 31 && c < 127) {
		m.emit(string([]byte{byte(c)}))
	} else if c > 154 && c < 252 {
		m.putRune(m.accent(c))
	}
}

func (m *Machine) putRune(r int) {
	if r < 32 || r == 127 || r > 0x10ffff || r >= 0xd800 && r < 0xe000 {
		return // control characters and broken runes
	}
	if len(m.tables) > 0 {
		m.putc('?')
		return
	}
	m.emit(string(rune(r)))
}

func (m *Machine) print(s string) {
	if len(m.tables) == 0 && m.win == 0 {
		m.emit(s)
		return
	}
	for _, r := range s {
		if r < 127 {
			m.putc(int(r))
		} else {
			m.putRune(int(r))
		}
	}
}

// emit sends text to the current window. In the upper window s is a single
// character and lands on a grid.
func (m *Machine) emit(s string) {
	if m.win == 0 {
		if !m.mute && len(m.out) < maxOut {
			m.out = append(m.out, s...)
		}
		return
	}
	if s == "\n" {
		m.row++
		m.col = 0
		return
	}
	if m.row < 0 || m.row >= len(m.upper) || m.col < 0 || m.col >= width {
		return
	}
	line := m.upper[m.row]
	for len(line) <= m.col {
		line = append(line, ' ')
	}
	line[m.col] = s[0]
	m.upper[m.row] = line
	m.col++
}

const accents = "äöüÄÖÜß»«ëïÿËÏáéíóúýÁÉÍÓÚÝàèìòùÀÈÌÒÙâêîôûÂÊÎÔÛåÅøØãñõÃÑÕæÆçÇþðÞÐ£œŒ¡¿"

// accent translates ZSCII 155 and up to Unicode, through the story's own
// table if it has one.
func (m *Machine) accent(c int) int {
	c -= 155
	if m.ver >= 5 {
		if x := m.word(0x36); x != 0 && m.word(x) > 2 {
			if t := m.word(x + 6); t != 0 {
				if c < int(m.mem[t]) {
					return m.word(t + 1 + 2*c)
				}
				return '?'
			}
		}
	}
	for _, r := range accents {
		if c == 0 {
			return int(r)
		}
		c--
	}
	return '?'
}

// Output returns what the story printed since the last call and forgets it.
func (m *Machine) Output() string {
	s := string(m.out)
	m.out = m.out[:0]
	return s
}

// Upper returns the rows of the upper window, where later stories draw their
// status line. Version 3 leaves the status line to the interpreter; use
// Global and ObjectName.
func (m *Machine) Upper() []string {
	rows := make([]string, len(m.upper))
	for i, line := range m.upper {
		rows[i] = string(line)
	}
	return rows
}

// split gives the upper window n rows.
func (m *Machine) split(n int) {
	if n > 255 {
		n = 255
	}
	for len(m.upper) < n {
		m.upper = append(m.upper, nil)
	}
	m.upper = m.upper[:n]
}

// erase clears window w; -1 also closes the upper window.
func (m *Machine) erase(w int) {
	if w == 0 {
		return
	}
	for i := range m.upper {
		m.upper[i] = nil
	}
	if w == -1 {
		m.upper = nil
		m.win = 0
	}
}

// stream opens output stream n, or closes it when n is negative. Stream 3
// writes to the table at t and nests.
func (m *Machine) stream(n, t int) {
	switch n {
	case 1, -1:
		m.mute = n < 0
	case 3:
		if len(m.tables) == 16 {
			fail("too many open tables")
		}
		m.putWord(t, 0)
		m.tables = append(m.tables, t)
	case -3:
		if k := len(m.tables); k > 0 {
			m.tables = m.tables[:k-1]
		}
	}
}

// printTable prints h rows of w characters from memory, skipping some bytes
// between rows, as a block whose left edge is the cursor.
func (m *Machine) printTable(a, w, h, skip int) {
	if w*h > maxOut {
		fail("print_table is too large")
	}
	left := m.col
	for y := 0; y < h; y++ {
		if y > 0 {
			m.putc('\n')
			if m.win == 1 {
				m.col = left
			}
		}
		for x := 0; x < w; x++ {
			m.putc(int(m.mem[a]))
			a++
		}
		a += skip
	}
}
