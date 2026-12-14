// Package zm is a Z-machine, the virtual machine Infocom designed in 1979 to
// ship one Zork to every home computer. It runs story files of versions 3, 4,
// 5, 7 and 8 unmodified.
//
// The package knows nothing about a chain: no addresses, no heights, no
// storage. It uses only the part of Gno that is also Go, so the same files
// compile with the Go toolchain and behave identically there.
//
//	m, err := zm.New(story, 1)
//	m.Run(zm.Turn)          // runs to the first prompt
//	print(m.Output())       // West of House ...
//	m.Line("open mailbox")
//	m.Run(zm.Turn)
//	saved := m.Save()       // a few hundred bytes, enough to continue
//
// Text styles, colours, sound and timed input are accepted and ignored: the
// output is plain text.
package zm

import (
	"errors"
	"strconv"
)

// Status says why Run returned.
type Status int

const (
	Running  Status = iota // not stopped
	NeedLine               // waiting for Line
	NeedChar               // waiting for Key
	Halted                 // the story ended
	Budget                 // Run's budget was spent; call Run again
	Failed                 // the story did something illegal, see Err
)

// Turn is a budget no ordinary turn comes close to spending. Zork I takes
// about 250 jumps and calls to answer a command.
const Turn = 200000

// Machine is one story in progress.
type Machine struct {
	// Jumps counts the backward jumps and calls taken so far.
	Jumps int

	orig   []byte // the story as published, never written
	mem    []byte // the story as played
	ver    int
	static int // first address past dynamic memory
	glob   int // global variables
	props  int // property defaults
	objs   int // where object 0 would be
	dict   int
	abbr   int
	pack   int // packed address multiplier
	rOff   int // routine and string offsets, version 7
	sOff   int
	alpha  string // the three alphabets, 26 letters each

	pc  int
	sp  int   // next free slot of stk
	fp  int   // local v of the current routine is stk[fp+v]
	stk []int // frames, locals and evaluation stack
	ext [4]int // operands 5 to 8 of the rare long calls

	status  Status
	err     string
	seed    uint32
	rng     uint32
	step    int // predictable random: count 1..step when step > 0
	count   int
	rdText  int // where the pending input goes
	rdParse int
	rdStore int
	undo    []string
	plain   bool // never fuse loops; a test compares the two

	out     []byte
	mute    bool  // output stream 1 is off
	tables  []int // open tables of output stream 3
	win     int
	upper   [][]byte
	row     int
	col     int
}

const (
	alphabets = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ \n0123456789.,!?_#'\"/\\-:()"
	width     = 80
)

// New prepares a story to run from its beginning. Every random number the
// story draws follows from seed, and the generator is the one Frotz uses, so
// `dfrotz -s <seed>` plays the same game. The story is copied, not kept.
func New(story []byte, seed uint32) (*Machine, error) {
	if err := Check(story); err != nil {
		return nil, err
	}
	m := &Machine{orig: story, ver: int(story[0]), alpha: alphabets, seed: seed, rng: seed}
	m.mem = append([]byte(nil), story...)
	m.static = m.word(0x0e)
	m.glob = m.word(0x0c)
	m.props = m.word(0x0a)
	m.dict = m.word(0x08)
	m.abbr = m.word(0x18)
	m.objs = m.props + 126 - 14
	m.pack = 4
	switch m.ver {
	case 3:
		m.objs = m.props + 62 - 9
		m.pack = 2
	case 7:
		m.rOff = m.word(0x28) * 8
		m.sOff = m.word(0x2a) * 8
	case 8:
		m.pack = 8
	}
	if m.ver >= 5 {
		if a := m.word(0x34); a != 0 {
			m.alpha = printable(m.mem[a:a+52]) + " \n" + printable(m.mem[a+54:a+78])
		}
	}
	m.out = make([]byte, 0, 1024)
	m.stk = make([]int, 1024)
	m.reset()
	return m, nil
}

// Check reports whether story looks like a story file this package can run.
func Check(story []byte) error {
	if len(story) < 64 {
		return errors.New("zm: no story header")
	}
	v := story[0]
	if v != 3 && v != 4 && v != 5 && v != 7 && v != 8 {
		return errors.New("zm: unsupported version " + strconv.Itoa(int(v)))
	}
	static := int(story[0x0e])<<8 | int(story[0x0f])
	if static < 64 || static > len(story) {
		return errors.New("zm: static memory starts outside the story")
	}
	// The header holds the length in units of 2, 4 or 8 bytes and a sum of
	// every byte after it. Very old files leave both zero.
	glob := int(story[0x0c])<<8 | int(story[0x0d])
	if glob < 64 || glob+480 > static {
		return errors.New("zm: global variables outside dynamic memory")
	}
	size := int(story[0x1a])<<8 | int(story[0x1b])
	if v == 3 {
		size *= 2
	} else if v <= 5 {
		size *= 4
	} else {
		size *= 8
	}
	if size > len(story) {
		return errors.New("zm: story is cut short")
	}
	return nil
}

// printable copies b with anything outside printable ASCII made "?".
func printable(b []byte) string {
	out := make([]byte, len(b))
	for i, c := range b {
		if c < 32 || c > 126 {
			c = '?'
		}
		out[i] = c
	}
	return string(out)
}

// Release returns the story's release number and serial, which together name
// a build: Zork I here is 119 and 880429.
func Release(story []byte) (int, string) {
	return int(story[2])<<8 | int(story[3]), string(story[0x12:0x18])
}

// reset puts memory, stack and program counter where a story begins.
func (m *Machine) reset() {
	copy(m.mem, m.orig[:m.static])
	m.header()
	m.pc = m.word(0x06)
	m.sp, m.fp = 1, 0
	m.rng, m.step, m.count = m.seed, 0, 0
}

// header fills in the fields that describe the interpreter: plain text, 80
// columns, a screen that never scrolls away, Standard 1.1.
func (m *Machine) header() {
	mem := m.mem
	if m.ver == 3 {
		mem[1] = byte(int(mem[1])&0x8f | 0x20)
	} else {
		mem[1] = 0
		mem[0x1e], mem[0x1f] = 6, 'A'
		mem[0x20], mem[0x21] = 255, width
	}
	if m.ver >= 5 {
		m.setWord(0x22, width)
		m.setWord(0x24, 255)
		mem[0x26], mem[0x27] = 1, 1
		mem[0x2c], mem[0x2d] = 1, 1
	}
	mem[0x11] = byte(int(mem[0x11]) & 0x53)
	mem[0x32], mem[0x33] = 1, 1
}

// Status returns the state Run left the machine in.
func (m *Machine) Status() Status { return m.status }

// Err says what went wrong when the status is Failed.
func (m *Machine) Err() string { return m.err }

// Global returns global variable n. In every version 3 story, and in stories
// compiled by Inform, globals 0, 1 and 2 are the location, score and turns
// shown on the status line.
func (m *Machine) Global(n int) int { return m.word(m.glob + 2*n) }

// Signed reads a 16-bit value as the signed number a story means by it.
func Signed(v int) int {
	if v > 0x7fff {
		return v - 0x10000
	}
	return v
}

// fail stops the story. Run turns the panic into the Failed status.
func fail(why string) { panic("zm: " + why) }

func (m *Machine) word(a int) int { return int(m.mem[a])<<8 | int(m.mem[a+1]) }

func (m *Machine) setWord(a, v int) {
	m.mem[a], m.mem[a+1] = byte(v>>8), byte(v)
}

// putByte and putWord write where a story may write.
func (m *Machine) putByte(a, v int) {
	a &= 0xffff
	if a >= m.static {
		fail("write to static memory")
	}
	m.mem[a] = byte(v)
}

func (m *Machine) putWord(a, v int) {
	m.putByte(a, v>>8)
	m.putByte(a+1, v)
}

func (m *Machine) pop() int {
	if m.sp < 2 {
		fail("stack underflow")
	}
	m.sp--
	return m.stk[m.sp]
}

// get and set access a variable: 0 is the top of the stack, 1 to 15 are
// locals, the rest are globals.
func (m *Machine) get(v int) int {
	if v == 0 {
		return m.pop()
	}
	if v < 16 {
		return m.stk[m.fp+v]
	}
	return m.word(m.glob + 2*v - 32)
}

func (m *Machine) set(v, x int) {
	x &= 0xffff
	if v == 0 {
		m.stk[m.sp] = x
		m.sp++
	} else if v < 16 {
		m.stk[m.fp+v] = x
	} else {
		m.setWord(m.glob+2*v-32, x)
	}
}

// peek and poke access a variable a story names indirectly. Then variable 0
// means the top of the stack in place: nothing is pushed or popped.
func (m *Machine) peek(v int) int {
	if v == 0 {
		return m.stk[m.sp-1]
	}
	return m.get(v)
}

func (m *Machine) poke(v, x int) {
	if v == 0 {
		m.stk[m.sp-1] = x & 0xffff
	} else {
		m.set(v, x)
	}
}
