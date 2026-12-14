package zm

// Line answers NeedLine with what the player typed. Letters are lowered, as
// the standard asks, and anything a typewriter could not type is dropped.
func (m *Machine) Line(s string) {
	if m.status != NeedLine {
		return
	}
	defer m.recover()
	mem := m.mem
	room := int(mem[m.rdText])
	at := m.rdText + 1
	if m.ver < 5 {
		room-- // for the zero that ends the line
	} else {
		at++
	}
	if at+room >= m.static {
		fail("the input buffer is outside dynamic memory")
	}
	n := 0
	for i := 0; i < len(s) && n < room; i++ {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c > 31 && c < 127 {
			mem[at+n] = c
			n++
		}
	}
	if m.ver < 5 {
		mem[at+n] = 0
	} else {
		mem[at-1] = byte(n)
	}
	if m.rdParse != 0 {
		m.tokenise(m.rdText, m.rdParse, m.dict, false)
	}
	m.status = Running
	if m.rdStore >= 0 {
		m.set(m.rdStore, 13) // ended by the return key
	}
}

// Key answers NeedChar with one ZSCII character. Return is 13.
func (m *Machine) Key(c int) {
	if m.status != NeedChar {
		return
	}
	defer m.recover()
	m.status = Running
	m.set(m.rdStore, c)
}

// Knows reports whether word is in the story's dictionary. Stories store six
// or nine letters of a word, so "lantern" is known to Zork as "lanter" and
// anything else starting with those letters is known too.
func (m *Machine) Knows(word string) (known bool) {
	defer func() {
		if recover() != nil {
			known = false
		}
	}()
	return word != "" && m.lookup(word, m.dict) != 0
}

// tokenise splits the line at text into words and writes one entry per word
// at parse: its dictionary address, length and position. With keep, entries
// of unknown words are left as they were.
func (m *Machine) tokenise(text, parse, dict int, keep bool) {
	mem := m.mem
	start, end := text+1, text+1
	if m.ver < 5 {
		for mem[end] != 0 {
			end++
		}
	} else {
		start++
		end = start + int(mem[text+1])
	}
	seps := string(mem[dict+1 : dict+1+int(mem[dict])])
	most := int(mem[parse])
	n := 0
	at := parse + 2
	for i := start; i < end && n < most; {
		if mem[i] == ' ' {
			i++
			continue
		}
		j := i + 1
		if !has(seps, mem[i]) {
			for j < end && mem[j] != ' ' && !has(seps, mem[j]) {
				j++
			}
		}
		entry := m.lookup(string(mem[i:j]), dict)
		if entry != 0 || !keep {
			m.putWord(at, entry)
		}
		m.putByte(at+2, j-i)
		m.putByte(at+3, i-text)
		at += 4
		n++
		i = j
	}
	m.putByte(parse+1, n)
}

// lookup returns the address of word in the dictionary at d, or 0. Entries
// are sorted unless their count is negative.
func (m *Machine) lookup(word string, d int) int {
	mem := m.mem
	key := m.encode(word)
	if m.ver == 3 {
		key = key[:4]
	}
	d += 1 + int(mem[d])
	size := int(mem[d])
	lo, hi := 0, Signed(m.word(d+1))
	d += 3
	if hi < 0 {
		for ; hi < 0; hi++ {
			if string(mem[d:d+len(key)]) == key {
				return d
			}
			d += size
		}
		return 0
	}
	for lo < hi {
		mid := (lo + hi) / 2
		a := d + mid*size
		e := string(mem[a : a+len(key)])
		if e == key {
			return a
		}
		if e < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return 0
}

// encode packs a word the way dictionaries store it: cut or padded to 6 codes
// in version 3 and 9 later, always as 6 bytes.
func (m *Machine) encode(word string) string {
	codes := 9
	if m.ver == 3 {
		codes = 6
	}
	z := make([]int, 0, 16)
	for i := 0; i < len(word) && len(z) < codes; i++ {
		p := m.letter(word[i])
		if p < 0 {
			z = append(z, 5, 6, int(word[i])>>5, int(word[i])&31)
			continue
		}
		if p > 25 {
			z = append(z, 3+p/26)
		}
		z = append(z, p%26+6)
	}
	for len(z) < 9 {
		z = append(z, 5)
	}
	out := make([]byte, 6)
	for i := 0; i < 3; i++ {
		w := z[3*i]<<10 | z[3*i+1]<<5 | z[3*i+2]
		if 3*i+3 == codes {
			w |= 0x8000
		}
		out[2*i], out[2*i+1] = byte(w>>8), byte(w)
	}
	return string(out)
}

// letter returns the place of c in the alphabets, or -1.
func (m *Machine) letter(c byte) int {
	if c >= 'a' && c <= 'z' && m.alpha[int(c-'a')] == c {
		return int(c - 'a')
	}
	for i := 0; i < 78; i++ {
		if m.alpha[i] == c && i != 52 && i != 53 {
			return i
		}
	}
	return -1
}

func has(s string, c byte) bool {
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			return true
		}
	}
	return false
}
