// Package chip8 is a pure CHIP-8 interpreter: 35 opcodes, 4 KB of memory,
// 16 registers, a 16-level stack, two timers and a 64x32 framebuffer.
//
// It imports no chain packages, so the same files build and test under both
// `gno test` and `go test`. A realm keeps a Machine as a plain value and
// advances it inside transactions with Step, Press and Run.
//
// Time is virtual: one executed instruction is one cycle and costs one unit
// of fuel. The timers tick once every Quirks.CyclesPerFrame cycles (a
// virtual 60 Hz frame). Running out of fuel is not an error: Step returns
// OutOfFuel and the next Step resumes exactly where this one stopped.
//
// Determinism: CXNN draws from a xorshift64 generator whose state lives in
// Machine.Seed. It is predictable on purpose; every validator must compute
// the same frame. Do not use it for anything that needs secrecy.
package chip8

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

// Memory layout and screen size.
const (
	MemSize    = 4096
	FontAddr   = 0x050 // the 16 built-in hex digit sprites, 5 bytes each
	RomAddr    = 0x200 // programs load and start here
	MaxRomSize = MemSize - RomAddr
	Width      = 64
	Height     = 32
	StackDepth = 16
	NoKey      = -1
)

// Status is what Step reports when it returns.
type Status uint8

const (
	// Running is the normal state of a machine that can still execute.
	Running Status = iota
	// WaitingKey: FX0A is waiting for a key press and release. No cycles burn while waiting.
	WaitingKey
	// Halted: a jump (1NNN, or BNNN after adding the register) landed on its own
	// address, the CHIP-8 "stop" idiom: nothing but the timers could ever change
	// again. Sticky.
	Halted
	// Trapped: the program hit an instruction this machine refuses to run. Sticky; see Fault.
	Trapped
	// OutOfFuel: the fuel budget ran out. Progress is kept; call Step again to resume.
	OutOfFuel
)

func (s Status) String() string {
	switch s {
	case Running:
		return "RUNNING"
	case WaitingKey:
		return "WAITING FOR KEY"
	case Halted:
		return "HALTED"
	case Trapped:
		return "TRAPPED"
	case OutOfFuel:
		return "OUT OF FUEL"
	}
	return "UNKNOWN"
}

// Fault says why a machine trapped.
type Fault uint8

const (
	FaultNone Fault = iota
	// FaultMachineCode: 0NNN asks the COSMAC VIP to run native 1802 code, which no
	// interpreter can do. Octo refuses it the same way ("machine code is not supported").
	FaultMachineCode
	// FaultUnknownOpcode: not one of the 35 CHIP-8 opcodes. SCHIP and XO-CHIP
	// opcodes land here, except their 00xx ones, which decode as 0NNN and trap
	// with FaultMachineCode.
	FaultUnknownOpcode
	// FaultStackOverflow: 2NNN with all StackDepth slots in use.
	FaultStackOverflow
	// FaultStackUnderflow: 00EE with an empty stack.
	FaultStackUnderflow
	// FaultNotLoaded: Step on a Machine that never went through Load (CyclesPerFrame = 0).
	FaultNotLoaded
)

func (f Fault) String() string {
	switch f {
	case FaultNone:
		return "none"
	case FaultMachineCode:
		return "0NNN machine-code call is not supported"
	case FaultUnknownOpcode:
		return "unknown opcode (CHIP-8 only; SCHIP/XO-CHIP opcodes trap)"
	case FaultStackOverflow:
		return "call stack overflow (16 levels)"
	case FaultStackUnderflow:
		return "return with an empty call stack"
	case FaultNotLoaded:
		return "machine not loaded (CyclesPerFrame is 0)"
	}
	return "unknown fault"
}

// Machine is the whole computer. It is a value type with fixed-size arrays
// only, so a realm can persist it, copy it (Fork) and snapshot it.
type Machine struct {
	Mem     [MemSize]byte    // ROM at RomAddr, font at FontAddr; addresses wrap modulo 4096
	V       [16]uint8        // V0..VF
	I, PC   uint16           // index register, program counter
	Stack   [StackDepth]uint16
	SP      uint8            // number of return addresses on Stack
	DT, ST  uint8            // delay and sound timers, tick every Q.CyclesPerFrame cycles
	FB      [Height]uint64   // 64x32 framebuffer, one uint64 per row, bit 63 = x 0
	Keys    uint16           // keys held down, key k = 1<<k
	Wait    int8             // NoKey, or the register FX0A is waiting to fill
	WaitKey int8             // key latched by FX0A (pressed while waiting); NoKey until then
	Cycle   uint64           // cycles since load: executed instructions plus display-wait idle
	Idle    uint32           // display-wait cycles still owed after a fuel-limited Step
	Seed    uint64           // xorshift64 state for CXNN
	LastKey int8             // key of the last Press, NoKey after Load/Run
	KeyRead bool             // the program read LastKey while it was down (EX9E/EXA1/FX0A)
	State   Status           // Running, Halted or Trapped (sticky)
	Fault   Fault            // why the machine trapped
	FaultPC uint16           // address of the instruction that halted or trapped
	Q       Quirks
}

var font = [80]byte{
	0xF0, 0x90, 0x90, 0x90, 0xF0, // 0
	0x20, 0x60, 0x20, 0x20, 0x70, // 1
	0xF0, 0x10, 0xF0, 0x80, 0xF0, // 2
	0xF0, 0x10, 0xF0, 0x10, 0xF0, // 3
	0x90, 0x90, 0xF0, 0x10, 0x10, // 4
	0xF0, 0x80, 0xF0, 0x10, 0xF0, // 5
	0xF0, 0x80, 0xF0, 0x90, 0xF0, // 6
	0xF0, 0x10, 0x20, 0x40, 0x40, // 7
	0xF0, 0x90, 0xF0, 0x90, 0xF0, // 8
	0xF0, 0x90, 0xF0, 0x10, 0xF0, // 9
	0xF0, 0x90, 0xF0, 0x90, 0x90, // A
	0xE0, 0x90, 0xE0, 0x90, 0xE0, // B
	0xF0, 0x80, 0x80, 0x80, 0xF0, // C
	0xE0, 0x90, 0x90, 0x90, 0xE0, // D
	0xF0, 0x80, 0xF0, 0x80, 0xF0, // E
	0xF0, 0x80, 0xF0, 0x80, 0x80, // F
}

// seedFallback replaces a zero seed: xorshift64 never leaves the all-zero state.
const seedFallback uint64 = 0x9E3779B97F4A7C15

// RomSeed returns the CXNN seed for a ROM: the first 8 bytes of SHA-256(rom),
// big-endian. Every machine that loads the same ROM draws the same numbers,
// so scores on one ROM compare.
func RomSeed(rom []byte) uint64 {
	sum := sha256.Sum256(rom)
	var s uint64
	for i := 0; i < 8; i++ {
		s = s<<8 | uint64(sum[i])
	}
	return s
}

// New returns a machine with rom loaded, ready to Step. seed is the CXNN
// generator state; pass 0 to use RomSeed(rom), the per-ROM default.
func New(rom []byte, q Quirks, seed uint64) (*Machine, error) {
	m := &Machine{}
	if err := m.Load(rom, q, seed); err != nil {
		return nil, err
	}
	return m, nil
}

// Load resets m in place: memory cleared, font and rom loaded, registers,
// timers, screen, keys and stop state zeroed, PC at RomAddr. seed 0 means
// RomSeed(rom).
func (m *Machine) Load(rom []byte, q Quirks, seed uint64) error {
	if len(rom) == 0 {
		return errors.New("chip8: empty ROM")
	}
	if len(rom) > MaxRomSize {
		return errors.New("chip8: ROM larger than 3584 bytes")
	}
	if q.CyclesPerFrame == 0 {
		return errors.New("chip8: CyclesPerFrame must be at least 1")
	}
	*m = Machine{}
	copy(m.Mem[FontAddr:], font[:])
	copy(m.Mem[RomAddr:], rom)
	m.PC = RomAddr
	m.Wait = NoKey
	m.WaitKey = NoKey
	m.LastKey = NoKey
	if seed == 0 {
		seed = RomSeed(rom)
	}
	if seed == 0 {
		seed = seedFallback // xorshift64 must not start at 0
	}
	m.Seed = seed
	m.Q = q
	return nil
}

// SetKey presses (down = true) or releases key k (0..F; higher bits ignored).
// A press while FX0A waits latches the key. Releasing the latched key
// completes FX0A at once (Vx = key), with no fuel needed: release always
// resolves the latch, so a key is never carried into the next transaction.
func (m *Machine) SetKey(k uint8, down bool) {
	k &= 0x0F
	if down {
		m.Keys |= 1 << k
		m.latch()
		return
	}
	m.Keys &^= 1 << k
	if m.Wait >= 0 && m.WaitKey == int8(k) {
		m.V[m.Wait] = k
		m.Wait = NoKey
		m.WaitKey = NoKey
	}
}

// latch records the lowest key held down while FX0A waits with nothing latched yet.
func (m *Machine) latch() {
	if m.Wait < 0 || m.WaitKey >= 0 || m.Keys == 0 {
		return
	}
	for k := int8(0); k < 16; k++ {
		if m.Keys&(1<<uint8(k)) != 0 {
			m.WaitKey = k
			if k == m.LastKey {
				m.KeyRead = true
			}
			return
		}
	}
}

// Press is one keypress inside one transaction: key k is held down for
// hold = min(n, 6*CyclesPerFrame) cycles (phase 1), released, and the rest
// of the n-cycle batch runs (phase 2). If the program reaches FX0A while
// the key is down, FX0A latches it and the rest of the hold passes as idle
// time with the key down (timers tick, as on the VIP); the release then
// completes FX0A even when no fuel is left. Press sets LastKey = k and
// KeyRead = false first; KeyRead turns true if the program reads k while it
// is down. On a Halted or Trapped machine Press returns at once, 0 fuel used.
func (m *Machine) Press(k uint8, n int64) (int64, Status) {
	k &= 0x0F
	m.LastKey = int8(k)
	m.KeyRead = false
	if m.State == Halted || m.State == Trapped {
		return 0, m.State
	}
	if n < 0 {
		n = 0
	}
	hold := 6 * int64(m.Q.CyclesPerFrame)
	if hold > n {
		hold = n
	}
	m.dropKeys()
	m.SetKey(k, true)
	used, st := m.Step(hold)
	m.SetKey(k, false)
	if st == Halted || st == Trapped {
		return used, st
	}
	more, st := m.Step(n - used)
	return used + more, st
}

// Run executes up to n cycles with no key held. It clears LastKey and KeyRead.
func (m *Machine) Run(n int64) (int64, Status) {
	m.LastKey = NoKey
	m.KeyRead = false
	m.dropKeys()
	return m.Step(n)
}

// dropKeys releases every key without completing FX0A and forgets a key
// that FX0A latched but never saw released (possible only through direct
// SetKey calls), so no key is carried into the next batch.
func (m *Machine) dropKeys() {
	m.Keys = 0
	if m.Wait >= 0 {
		m.WaitKey = NoKey
	}
}

// Fork returns a copy of m for a new owner: the same memory, registers,
// screen, clock and CXNN state, so the fork's next frames match what m would
// draw, but without m's key echo (LastKey, KeyRead) or held keys.
func (m *Machine) Fork() Machine {
	c := *m
	c.LastKey = NoKey
	c.KeyRead = false
	c.dropKeys()
	return c
}

// advance moves the virtual clock forward n cycles and ticks the timers once
// per frame boundary crossed, in O(1).
func (m *Machine) advance(n uint64) {
	cpf := uint64(m.Q.CyclesPerFrame)
	frames := (m.Cycle+n)/cpf - m.Cycle/cpf
	m.Cycle += n
	if frames == 0 {
		return
	}
	if uint64(m.DT) > frames {
		m.DT -= uint8(frames)
	} else {
		m.DT = 0
	}
	if uint64(m.ST) > frames {
		m.ST -= uint8(frames)
	} else {
		m.ST = 0
	}
}

// payIdle pays up to budget owed display-wait cycles and returns how many it paid.
func (m *Machine) payIdle(budget int64) int64 {
	if m.Idle == 0 || budget <= 0 {
		return 0
	}
	j := int64(m.Idle)
	if j > budget {
		j = budget
	}
	m.advance(uint64(j))
	m.Idle -= uint32(j)
	return j
}

// Step executes until fuel runs out, the program waits for a key, halts or
// traps. Fuel is virtual time: each instruction costs 1 fuel; with
// Quirks.DisplayWait each DXYN is followed by idle cycles up to the next frame
// boundary, also 1 fuel each and skipped in one O(1) jump. Idle cycles a short
// budget cannot cover are kept in m.Idle and paid first on the next Step, so
// fuel is never overshot. While FX0A waits, the rest of the fuel passes as
// idle time too (timers keep ticking) and Step returns WaitingKey.
func (m *Machine) Step(fuel int64) (int64, Status) {
	if m.State == Halted || m.State == Trapped {
		return 0, m.State
	}
	if m.Q.CyclesPerFrame == 0 {
		m.trap(m.PC, FaultNotLoaded)
		return 0, Trapped
	}
	cpf := uint64(m.Q.CyclesPerFrame)
	var used int64
	if m.Idle > 0 {
		used = m.payIdle(fuel)
		if m.Idle > 0 {
			return used, OutOfFuel
		}
	}
	for {
		if m.Wait >= 0 {
			if m.WaitKey >= 0 && m.Keys&(1<<uint8(m.WaitKey)) == 0 {
				// latched key already released: complete FX0A
				m.V[m.Wait] = uint8(m.WaitKey)
				m.Wait = NoKey
				m.WaitKey = NoKey
			} else {
				// The clock keeps running while FX0A waits, as on the VIP and in
				// Octo: the rest of the fuel passes as idle time (timers tick)
				// in one O(1) jump. Timendus 6-keypad test 3 checks this.
				m.latch()
				if used < fuel {
					m.advance(uint64(fuel - used))
					used = fuel
				}
				return used, WaitingKey
			}
		}
		if used >= fuel {
			return used, OutOfFuel
		}
		drew := m.exec()
		used++
		// advance(1), inlined: the hot path pays one modulo, not two divisions.
		m.Cycle++
		if m.Cycle%cpf == 0 {
			if m.DT > 0 {
				m.DT--
			}
			if m.ST > 0 {
				m.ST--
			}
		}
		if m.State != Running {
			return used, m.State
		}
		if drew && m.Q.DisplayWait {
			if r := m.Cycle % cpf; r != 0 {
				m.Idle = uint32(cpf - r)
				used += m.payIdle(fuel - used)
				if m.Idle > 0 {
					return used, OutOfFuel
				}
			}
		}
	}
}

func (m *Machine) trap(pc uint16, f Fault) {
	m.State = Trapped
	m.Fault = f
	m.FaultPC = pc
}

func (m *Machine) jump(pc, target uint16) {
	target &= 0x0FFF
	m.PC = target
	if target == pc {
		m.State = Halted
		m.FaultPC = pc
	}
}

// exec runs the one instruction at PC and reports whether it was DXYN.
func (m *Machine) exec() bool {
	pc := m.PC & 0x0FFF
	op := uint16(m.Mem[pc])<<8 | uint16(m.Mem[(pc+1)&0x0FFF])
	m.PC = (pc + 2) & 0x0FFF
	x := uint8(op>>8) & 0x0F
	y := uint8(op>>4) & 0x0F
	nn := uint8(op)
	nnn := op & 0x0FFF
	switch op >> 12 {
	case 0x0:
		switch op {
		case 0x00E0:
			m.FB = [Height]uint64{}
		case 0x00EE:
			if m.SP == 0 {
				m.trap(pc, FaultStackUnderflow)
				return false
			}
			m.SP--
			m.PC = m.Stack[m.SP]
		default:
			m.trap(pc, FaultMachineCode)
		}
	case 0x1:
		m.jump(pc, nnn)
	case 0x2:
		if m.SP >= StackDepth {
			m.trap(pc, FaultStackOverflow)
			return false
		}
		m.Stack[m.SP] = m.PC
		m.SP++
		m.PC = nnn
	case 0x3:
		if m.V[x] == nn {
			m.PC = (m.PC + 2) & 0x0FFF
		}
	case 0x4:
		if m.V[x] != nn {
			m.PC = (m.PC + 2) & 0x0FFF
		}
	case 0x5:
		if op&0x000F != 0 {
			m.trap(pc, FaultUnknownOpcode)
			return false
		}
		if m.V[x] == m.V[y] {
			m.PC = (m.PC + 2) & 0x0FFF
		}
	case 0x6:
		m.V[x] = nn
	case 0x7:
		m.V[x] += nn // no carry flag
	case 0x8:
		m.alu(pc, x, y, uint8(op&0x000F))
	case 0x9:
		if op&0x000F != 0 {
			m.trap(pc, FaultUnknownOpcode)
			return false
		}
		if m.V[x] != m.V[y] {
			m.PC = (m.PC + 2) & 0x0FFF
		}
	case 0xA:
		m.I = nnn
	case 0xB:
		if m.Q.JumpVX {
			m.jump(pc, nnn+uint16(m.V[x]))
		} else {
			m.jump(pc, nnn+uint16(m.V[0]))
		}
	case 0xC:
		s := m.Seed
		s ^= s << 13
		s ^= s >> 7
		s ^= s << 17
		m.Seed = s
		m.V[x] = uint8(s>>56) & nn
	case 0xD:
		m.draw(m.V[x], m.V[y], uint8(op&0x000F))
		return true
	case 0xE:
		k := m.V[x] & 0x0F
		down := m.Keys&(1<<k) != 0
		switch nn {
		case 0x9E:
			if down {
				m.PC = (m.PC + 2) & 0x0FFF
			}
		case 0xA1:
			if !down {
				m.PC = (m.PC + 2) & 0x0FFF
			}
		default:
			m.trap(pc, FaultUnknownOpcode)
			return false
		}
		if down && int8(k) == m.LastKey {
			m.KeyRead = true
		}
	case 0xF:
		m.misc(pc, x, nn)
	}
	return false
}

// alu runs 8XYN. VF is always written after the result, so VF as the
// destination ends up holding the flag (VIP behaviour).
func (m *Machine) alu(pc uint16, x, y, n uint8) {
	vx, vy := m.V[x], m.V[y]
	switch n {
	case 0x0:
		m.V[x] = vy
	case 0x1:
		m.V[x] = vx | vy
		if m.Q.VFReset {
			m.V[0xF] = 0
		}
	case 0x2:
		m.V[x] = vx & vy
		if m.Q.VFReset {
			m.V[0xF] = 0
		}
	case 0x3:
		m.V[x] = vx ^ vy
		if m.Q.VFReset {
			m.V[0xF] = 0
		}
	case 0x4:
		sum := uint16(vx) + uint16(vy)
		m.V[x] = uint8(sum)
		m.V[0xF] = uint8(sum >> 8)
	case 0x5:
		m.V[x] = vx - vy
		m.V[0xF] = boolByte(vx >= vy)
	case 0x6:
		src := vx
		if m.Q.ShiftVY {
			src = vy
		}
		m.V[x] = src >> 1
		m.V[0xF] = src & 1
	case 0x7:
		m.V[x] = vy - vx
		m.V[0xF] = boolByte(vy >= vx)
	case 0xE:
		src := vx
		if m.Q.ShiftVY {
			src = vy
		}
		m.V[x] = src << 1
		m.V[0xF] = src >> 7
	default:
		m.trap(pc, FaultUnknownOpcode)
	}
}

func (m *Machine) misc(pc uint16, x, nn uint8) {
	switch nn {
	case 0x07:
		m.V[x] = m.DT
	case 0x0A:
		m.Wait = int8(x)
		m.WaitKey = NoKey
		m.latch()
	case 0x15:
		m.DT = m.V[x]
	case 0x18:
		m.ST = m.V[x]
	case 0x1E:
		m.I += uint16(m.V[x]) // VF untouched (VIP)
	case 0x29:
		m.I = FontAddr + uint16(m.V[x]&0x0F)*5
	case 0x33:
		v := m.V[x]
		m.Mem[m.I&0x0FFF] = v / 100
		m.Mem[(m.I+1)&0x0FFF] = v / 10 % 10
		m.Mem[(m.I+2)&0x0FFF] = v % 10
	case 0x55:
		for r := uint16(0); r <= uint16(x); r++ {
			m.Mem[(m.I+r)&0x0FFF] = m.V[r]
		}
		if m.Q.MemIncI {
			m.I += uint16(x) + 1
		}
	case 0x65:
		for r := uint16(0); r <= uint16(x); r++ {
			m.V[r] = m.Mem[(m.I+r)&0x0FFF]
		}
		if m.Q.MemIncI {
			m.I += uint16(x) + 1
		}
	default:
		m.trap(pc, FaultUnknownOpcode)
	}
}

// draw XORs an 8xN sprite from memory at I onto the screen at (vx, vy).
// The start position wraps (vx mod 64, vy mod 32). Pixels past an edge are
// clipped when Quirks.Clipping is on, else they wrap to the other side.
// VF = 1 if any lit pixel was turned off (collision), else 0; written last.
func (m *Machine) draw(vx, vy, n uint8) {
	x := uint64(vx % Width)
	y := int(vy % Height)
	rows := int(n)
	// back is the left shift that brings pixels pushed past column 63 round to
	// column 0. A shift by 64 yields 0 (Go and Gno spec), so with clipping, or
	// when nothing crosses the edge, the wrap term below is simply 0.
	back := 64 - x
	if m.Q.Clipping {
		back = 64
		if y+rows > Height {
			rows = Height - y
		}
	}
	addr := int(m.I)
	mem := m.Mem[:]
	fb := m.FB[:]
	var hit uint64
	for r := 0; r < rows; r++ {
		row := (y + r) & (Height - 1) // wraps only when clipping is off
		bits := uint64(mem[(addr+r)&0x0FFF]) << 56
		s := bits>>x | bits<<back
		old := fb[row]
		hit |= old & s
		fb[row] = old ^ s
	}
	if hit != 0 {
		m.V[0xF] = 1
	} else {
		m.V[0xF] = 0
	}
}

func boolByte(b bool) uint8 {
	if b {
		return 1
	}
	return 0
}

// Pixel reports whether the pixel at (x, y) is lit. Out-of-range coordinates wrap.
func (m *Machine) Pixel(x, y int) bool {
	return m.FB[((y%Height)+Height)%Height]&(uint64(1)<<(63-uint(((x%Width)+Width)%Width))) != 0
}

// FrameHash is hex(SHA-256(FB as 256 big-endian bytes)). Two machines show
// the same picture if and only if (barring SHA-256 collisions) their hashes match.
func (m *Machine) FrameHash() string {
	return FrameHash(m.FB)
}

// FrameHash hashes any framebuffer the same way as Machine.FrameHash.
func FrameHash(fb [Height]uint64) string {
	var b [Height * 8]byte
	for r := 0; r < Height; r++ {
		v := fb[r]
		for i := 7; i >= 0; i-- {
			b[r*8+i] = byte(v)
			v >>= 8
		}
	}
	sum := sha256.Sum256(b[:])
	return hex.EncodeToString(sum[:])
}
