// Package redcode is a Memory Array Redcode Simulator (MARS) for the
// "nano" Core War rules: core 80, 80 processes per warrior, 800 cycles,
// warriors of at most 5 instructions, minimum distance 5.
//
// The simulator follows the ICWS'94 draft as implemented by pMARS 0.9.x
// (src/sim.c): operands are evaluated A then B, pre-decrements and
// post-increments happen during evaluation, and the values an instruction
// works on are the ones captured while its operands were evaluated.
// P-space (LDP/STP) is not supported.
package redcode

const (
	CoreSize     = 80
	MaxProcesses = 80
	MaxCycles    = 800
	MaxLength    = 5
	MinDistance  = 5
)

// Opcodes.
const (
	DAT = iota
	MOV
	ADD
	SUB
	MUL
	DIV
	MOD
	JMP
	JMZ
	JMN
	DJN
	SPL
	SLT
	SEQ // CMP is an alias of SEQ
	SNE
	NOP
)

// Modifiers.
const (
	ModA = iota
	ModB
	ModAB
	ModBA
	ModF
	ModX
	ModI
)

// Addressing modes.
const (
	Imm  = iota // #
	Dir         // $
	AInd        // *
	BInd        // @
	APre        // {
	BPre        // <
	APost       // }
	BPost       // >
)

var opNames = []string{"DAT", "MOV", "ADD", "SUB", "MUL", "DIV", "MOD", "JMP", "JMZ", "JMN", "DJN", "SPL", "SLT", "SEQ", "SNE", "NOP"}
var modNames = []string{"A", "B", "AB", "BA", "F", "X", "I"}

const modeChars = "#$*@{<}>"

// Insn is one core cell. A and B are always kept in [0, CoreSize).
type Insn struct {
	Op, Mod, AM, BM int
	A, B            int
}

// String renders the instruction in canonical load-file form.
func (in Insn) String() string {
	return opNames[in.Op] + "." + modNames[in.Mod] + " " + string(modeChars[in.AM]) + itoa(signed(in.A)) + ", " + string(modeChars[in.BM]) + itoa(signed(in.B))
}

// signed shows a core value in the (-40, 40] range for readability.
func signed(v int) int {
	if v > CoreSize/2 {
		return v - CoreSize
	}
	return v
}

func fold(x int) int {
	x %= CoreSize
	if x < 0 {
		x += CoreSize
	}
	return x
}

// Warrior is an assembled program.
type Warrior struct {
	Name, Author string
	Code         []Insn
	Start        int // offset of the first instruction to execute
}

// emptyCell is what fills the core before warriors are loaded (pMARS
// INITIALINST, pmars.c 180-182).
func emptyCell() Insn { return Insn{Op: DAT, Mod: ModF, AM: Dir, BM: Dir} }

// Owner values for Core.Owner.
const (
	Unwritten = -1
)

type queue struct {
	buf        [MaxProcesses]int
	head, size int
}

func (q *queue) push(v int) {
	q.buf[(q.head+q.size)%MaxProcesses] = v
	q.size++
}

func (q *queue) pop() int {
	v := q.buf[q.head]
	q.head = (q.head + 1) % MaxProcesses
	q.size--
	return v
}

// Core is the full machine state of one round.
type Core struct {
	Mem    [CoreSize]Insn
	Owner  [CoreSize]int // warrior that last wrote the cell, Unwritten if none
	q      [2]queue
	Writes int
}

// Processes returns the queued program counters of warrior w, in execution order.
func (c *Core) Processes(w int) []int {
	q := &c.q[w]
	out := make([]int, q.size)
	for i := 0; i < q.size; i++ {
		out[i] = q.buf[(q.head+i)%MaxProcesses]
	}
	return out
}

// Alive reports whether warrior w still has a process.
func (c *Core) Alive(w int) bool { return c.q[w].size > 0 }

func (c *Core) wrote(addr, w int) {
	c.Owner[addr] = w
	c.Writes++
}

// NewCore loads warrior a at address 0 and warrior b at posB.
func NewCore(a, b *Warrior, posB int) *Core {
	c := &Core{}
	for i := 0; i < CoreSize; i++ {
		c.Owner[i] = Unwritten
		c.Mem[i] = emptyCell()
	}
	for i, in := range a.Code {
		c.Mem[i] = in
		c.Owner[i] = 0
	}
	for i, in := range b.Code {
		p := fold(posB + i)
		c.Mem[p] = in
		c.Owner[p] = 1
	}
	c.q[0].push(fold(a.Start))
	c.q[1].push(fold(posB + b.Start))
	return c
}

// operand evaluates one operand like pMARS. It returns the final address
// and the A and B values of the cell found there, captured before any
// post-increment.
func (c *Core) operand(w, pc, mode, val int) (addr, va, vb int) {
	addr = fold(pc + val)
	if mode == Dir {
		return addr, c.Mem[addr].A, c.Mem[addr].B
	}
	ptr := addr
	useA := mode == AInd || mode == APre || mode == APost
	var off int
	if useA {
		off = c.Mem[ptr].A
	} else {
		off = c.Mem[ptr].B
	}
	if mode == APre || mode == BPre {
		off = fold(off - 1)
		if useA {
			c.Mem[ptr].A = off
		} else {
			c.Mem[ptr].B = off
		}
		c.wrote(ptr, w)
	}
	addr = fold(ptr + off)
	va, vb = c.Mem[addr].A, c.Mem[addr].B
	if mode == APost || mode == BPost {
		off = fold(off + 1)
		if useA {
			c.Mem[ptr].A = off
		} else {
			c.Mem[ptr].B = off
		}
		c.wrote(ptr, w)
	}
	return addr, va, vb
}

// Step executes one instruction of warrior w. It returns false when the
// warrior has no process left afterwards.
func (c *Core) Step(w int) bool {
	q := &c.q[w]
	if q.size == 0 {
		return false
	}
	pc := q.buf[q.head]
	q.head++
	if q.head == MaxProcesses {
		q.head = 0
	}
	q.size--
	ir := c.Mem[pc]

	// A operand: aa/ab are the A and B values of the A-operand.
	var addrA, aa, ab int
	if ir.AM == Imm {
		addrA, aa, ab = pc, ir.A, ir.B
	} else if ir.AM == Dir {
		addrA = pc + ir.A
		if addrA >= CoreSize {
			addrA -= CoreSize
		}
		aa, ab = c.Mem[addrA].A, c.Mem[addrA].B
	} else {
		addrA, aa, ab = c.operand(w, pc, ir.AM, ir.A)
	}
	// B operand: ba/bb. An immediate B reads the current cell, after any
	// side effect of the A operand (pMARS behaviour).
	var addrB, ba, bb int
	if ir.BM == Imm {
		addrB, ba, bb = pc, c.Mem[pc].A, c.Mem[pc].B
	} else if ir.BM == Dir {
		addrB = pc + ir.B
		if addrB >= CoreSize {
			addrB -= CoreSize
		}
		ba, bb = c.Mem[addrB].A, c.Mem[addrB].B
	} else {
		addrB, ba, bb = c.operand(w, pc, ir.BM, ir.B)
	}

	next := pc + 1
	if next == CoreSize {
		next = 0
	}
	push := next // the address queued after this instruction
	t := &c.Mem[addrB]

	switch ir.Op {
	case DAT:
		return q.size > 0
	case MOV:
		switch ir.Mod {
		case ModA:
			t.A = aa
		case ModB:
			t.B = ab
		case ModAB:
			t.B = aa
		case ModBA:
			t.A = ab
		case ModF:
			t.A, t.B = aa, ab
		case ModX:
			t.A, t.B = ab, aa
		case ModI:
			src := c.Mem[addrA]
			t.Op, t.Mod, t.AM, t.BM = src.Op, src.Mod, src.AM, src.BM
			t.A, t.B = aa, ab
		}
		c.Owner[addrB] = w
		c.Writes++
	case ADD:
		switch ir.Mod {
		case ModA:
			t.A = (ba + aa) % CoreSize
		case ModB:
			t.B = (bb + ab) % CoreSize
		case ModAB:
			t.B = (bb + aa) % CoreSize
		case ModBA:
			t.A = (ba + ab) % CoreSize
		case ModF, ModI:
			t.A, t.B = (ba+aa)%CoreSize, (bb+ab)%CoreSize
		case ModX:
			t.A, t.B = (ba+ab)%CoreSize, (bb+aa)%CoreSize
		}
		c.Owner[addrB] = w
		c.Writes++
	case SUB:
		switch ir.Mod {
		case ModA:
			t.A = (ba - aa + CoreSize) % CoreSize
		case ModB:
			t.B = (bb - ab + CoreSize) % CoreSize
		case ModAB:
			t.B = (bb - aa + CoreSize) % CoreSize
		case ModBA:
			t.A = (ba - ab + CoreSize) % CoreSize
		case ModF, ModI:
			t.A, t.B = (ba-aa+CoreSize)%CoreSize, (bb-ab+CoreSize)%CoreSize
		case ModX:
			t.A, t.B = (ba-ab+CoreSize)%CoreSize, (bb-aa+CoreSize)%CoreSize
		}
		c.Owner[addrB] = w
		c.Writes++
	case MUL:
		switch ir.Mod {
		case ModA:
			t.A = ba * aa % CoreSize
		case ModB:
			t.B = bb * ab % CoreSize
		case ModAB:
			t.B = bb * aa % CoreSize
		case ModBA:
			t.A = ba * ab % CoreSize
		case ModF, ModI:
			t.A, t.B = ba*aa%CoreSize, bb*ab%CoreSize
		case ModX:
			t.A, t.B = ba*ab%CoreSize, bb*aa%CoreSize
		}
		c.Owner[addrB] = w
		c.Writes++
	case DIV, MOD:
		// dA: divisor for the A field, dB: divisor for the B field.
		var dA, dB int
		writeA, writeB := false, false
		switch ir.Mod {
		case ModA:
			dA, writeA = aa, true
		case ModB:
			dB, writeB = ab, true
		case ModAB:
			dB, writeB = aa, true
		case ModBA:
			dA, writeA = ab, true
		case ModF, ModI:
			dA, dB, writeA, writeB = aa, ab, true, true
		case ModX:
			dA, dB, writeA, writeB = ab, aa, true, true
		}
		dies := false
		if writeA {
			if dA == 0 {
				dies = true
			} else if ir.Op == DIV {
				t.A = ba / dA
			} else {
				t.A = ba % dA
			}
		}
		if writeB {
			if dB == 0 {
				dies = true
			} else if ir.Op == DIV {
				t.B = bb / dB
			} else {
				t.B = bb % dB
			}
		}
		if (writeA && dA != 0) || (writeB && dB != 0) {
			c.Owner[addrB] = w
			c.Writes++
		}
		if dies {
			return q.size > 0
		}
	case JMP:
		push = addrA
	case JMZ, JMN:
		var zero bool
		switch ir.Mod {
		case ModA, ModBA:
			zero = ba == 0
		case ModB, ModAB:
			zero = bb == 0
		default:
			zero = ba == 0 && bb == 0
		}
		if (ir.Op == JMZ) == zero {
			push = addrA
		}
	case DJN:
		var stop bool // true when the tested value(s) reach zero
		switch ir.Mod {
		case ModA, ModBA:
			t.A = fold(t.A - 1)
			stop = ba == 1
		case ModB, ModAB:
			t.B = fold(t.B - 1)
			stop = bb == 1
		default:
			t.B = fold(t.B - 1)
			t.A = fold(t.A - 1)
			stop = ba == 1 && bb == 1
		}
		c.Owner[addrB] = w
		c.Writes++
		if !stop {
			push = addrA
		}
	case SEQ, SNE:
		var eq bool
		switch ir.Mod {
		case ModA:
			eq = ba == aa
		case ModB:
			eq = bb == ab
		case ModAB:
			eq = bb == aa
		case ModBA:
			eq = ba == ab
		case ModF:
			eq = ba == aa && bb == ab
		case ModX:
			eq = bb == aa && ba == ab
		case ModI:
			x, y := c.Mem[addrB], c.Mem[addrA]
			eq = x.Op == y.Op && x.Mod == y.Mod && x.AM == y.AM && x.BM == y.BM && ba == aa && bb == ab
		}
		if (ir.Op == SEQ) == eq {
			push = fold(pc + 2)
		}
	case SLT:
		var lt bool
		switch ir.Mod {
		case ModA:
			lt = aa < ba
		case ModB:
			lt = ab < bb
		case ModAB:
			lt = aa < bb
		case ModBA:
			lt = ab < ba
		case ModF, ModI:
			lt = aa < ba && ab < bb
		case ModX:
			lt = aa < bb && ab < ba
		}
		if lt {
			push = fold(pc + 2)
		}
	case SPL:
		q.push(next)
		if q.size < MaxProcesses {
			q.push(addrA)
		}
		return true
	case NOP:
	}
	i := q.head + q.size
	if i >= MaxProcesses {
		i -= MaxProcesses
	}
	q.buf[i] = push
	q.size++
	return true
}

// Result of one round.
type Result struct {
	Winner int // 0 or 1, -1 for a tie
	Cycles int // cycles started before the round ended (1..MaxCycles)
	Writes int
}

// Battle runs one round. Warrior a is loaded at 0, b at posB. first (0 or 1)
// moves first in every cycle. stopAt > 0 stops after that many cycles and
// returns the core as it stands (for replays); Winner is then -1 unless the
// round already ended.
func Battle(a, b *Warrior, posB, first, stopAt int) (Result, *Core) {
	c := NewCore(a, b, posB)
	order := [2]int{first, 1 - first}
	limit := MaxCycles
	if stopAt > 0 && stopAt < limit {
		limit = stopAt
	}
	for cyc := 1; cyc <= limit; cyc++ {
		for _, w := range order {
			if !c.Step(w) {
				return Result{Winner: 1 - w, Cycles: cyc, Writes: c.Writes}, c
			}
		}
	}
	return Result{Winner: -1, Cycles: limit, Writes: c.Writes}, c
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b [20]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		b[i] = '-'
	}
	return string(b[i:])
}
