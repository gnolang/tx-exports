package zm

// Objects are the things of the world: rooms, doors, the troll, the player.
// They form a tree, carry up to 48 attributes, and have a list of numbered
// properties sorted from high to low. Version 3 packs an object in 9 bytes,
// later versions in 14.

// attr locates attribute a of object o: a byte and a bit in it.
func (m *Machine) attr(o, a int) (int, int) {
	if m.ver == 3 {
		return m.objs + o*9 + a>>3, 0x80 >> uint(a&7)
	}
	return m.objs + o*14 + a>>3, 0x80 >> uint(a&7)
}

// rel returns the parent (0), next sibling (1) or first child (2) of o.
func (m *Machine) rel(o, which int) int {
	if o == 0 {
		return 0
	}
	if m.ver == 3 {
		return int(m.mem[m.objs+o*9+4+which])
	}
	return m.word(m.objs + o*14 + 6 + which*2)
}

func (m *Machine) setRel(o, which, v int) {
	if m.ver == 3 {
		m.putByte(m.objs+o*9+4+which, v)
		return
	}
	m.putWord(m.objs+o*14+6+which*2, v)
}

// remove detaches o, with everything in it, from its parent.
func (m *Machine) remove(o int) {
	p := m.rel(o, 0)
	if p == 0 {
		return
	}
	next := m.rel(o, 1)
	c := m.rel(p, 2)
	if c == o {
		m.setRel(p, 2, next)
	}
	for n := 0; c != 0 && c != o; n++ {
		if n > 0xffff {
			fail("the object tree has a loop")
		}
		s := m.rel(c, 1)
		if s == o {
			m.setRel(c, 1, next)
		}
		c = s
	}
	m.setRel(o, 0, 0)
	m.setRel(o, 1, 0)
}

// insert makes o the first child of dst.
func (m *Machine) insert(o, dst int) {
	if o == 0 || dst == 0 {
		return
	}
	m.remove(o)
	m.setRel(o, 1, m.rel(dst, 2))
	m.setRel(dst, 2, o)
	m.setRel(o, 0, dst)
}

// propTable returns where o's short name and properties are.
func (m *Machine) propTable(o int) int {
	if m.ver == 3 {
		return m.word(m.objs + o*9 + 7)
	}
	return m.word(m.objs + o*14 + 12)
}

// propAt reads the property header at a: number, data address, data length.
func (m *Machine) propAt(a int) (int, int, int) {
	h := int(m.mem[a])
	if m.ver == 3 {
		return h & 31, a + 1, h>>5 + 1
	}
	if h < 0x80 {
		return h & 63, a + 1, h>>6 + 1
	}
	n := int(m.mem[a+1]) & 63
	if n == 0 {
		n = 64
	}
	return h & 63, a + 2, n
}

// firstProp returns where o's property list starts, past its short name.
func (m *Machine) firstProp(o int) int {
	a := m.propTable(o)
	return a + 1 + 2*int(m.mem[a])
}

// findProp returns the address and length of property p, or 0, 0.
func (m *Machine) findProp(o, p int) (int, int) {
	if o == 0 {
		return 0, 0
	}
	a := m.firstProp(o)
	for {
		num, at, n := m.propAt(a)
		if num == p && p != 0 {
			return at, n
		}
		if num <= p { // sorted, so it is not there
			return 0, 0
		}
		a = at + n
	}
}

func (m *Machine) getProp(o, p int) int {
	at, n := m.findProp(o, p)
	if at == 0 {
		if o == 0 {
			return 0
		}
		return m.word(m.props + p*2 - 2)
	}
	if n == 1 {
		return int(m.mem[at])
	}
	return m.word(at)
}

func (m *Machine) putProp(o, p, v int) {
	at, n := m.findProp(o, p)
	if at == 0 {
		fail("put_prop on a missing property")
	}
	if n == 1 {
		m.putByte(at, v)
	} else {
		m.putWord(at, v)
	}
}

// nextProp returns the number of the property after p, or of the first one
// when p is 0.
func (m *Machine) nextProp(o, p int) int {
	if o == 0 {
		return 0
	}
	a := m.firstProp(o)
	if p != 0 {
		at, n := m.findProp(o, p)
		if at == 0 {
			fail("get_next_prop on a missing property")
		}
		a = at + n
	}
	num, _, _ := m.propAt(a)
	return num
}

// propLen returns the length of the property whose data is at a.
func (m *Machine) propLen(a int) int {
	if a == 0 {
		return 0
	}
	h := int(m.mem[a-1])
	if m.ver == 3 {
		return h>>5 + 1
	}
	if h < 0x80 {
		return h>>6 + 1
	}
	if h&63 == 0 {
		return 64
	}
	return h & 63
}

// ObjectName returns the short name of object o: "West of House", "troll".
func (m *Machine) ObjectName(o int) string {
	if o == 0 {
		return ""
	}
	t := m.propTable(o)
	if m.mem[t] == 0 {
		return ""
	}
	return m.decode(t + 1)
}
