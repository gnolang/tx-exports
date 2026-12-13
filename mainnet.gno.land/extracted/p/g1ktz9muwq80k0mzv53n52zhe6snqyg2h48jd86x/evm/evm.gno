// Package evm is an Ethereum Virtual Machine interpreter written in pure Gno.
//
// It executes unmodified EVM bytecode (for example the output of solc). The
// package holds no state: storage is read through Context.Load, and writes are
// returned in Result so the caller decides whether to commit them. That makes
// reverts and read-only simulations trivial: just drop the writes.
//
// Not supported: calls between contracts, contract creation from bytecode,
// native value and EVM gas metering (the GnoVM meters gas instead). Opcodes
// that ask about things this machine does not have answer as an empty chain
// would: balances and block hashes are zero, and only the running contract
// has code.
package evm

import (
	"crypto/keccak256"
	"encoding/binary"
	"strconv"

	u256 "gno.land/p/onbloc/uint256/v0"
)

const (
	maxStack  = 1024
	maxMemory = 1 << 20
	gasLimit  = 30000000 // reported by GASLIMIT; nothing is metered against it
)

// Context is everything a contract can observe. Addresses are 20 raw bytes.
type Context struct {
	Code      string
	Jumps     string // from AnalyzeJumps(Code); computed when empty
	Input     []byte
	Address   string
	Caller    string
	Origin    string
	Timestamp int64
	Number    int64
	ChainID   uint64
	Creating  bool // Code is creation code: the contract has no code of its own yet

	// Load returns a storage value (big endian, leading zeros trimmed) for a
	// 32-byte key. A nil Load means empty storage.
	Load func(key string) string

	TraceLimit int // record up to this many steps in Result.Trace
}

// Write is one storage change. An empty Value means the slot became zero.
type Write struct {
	Key   string
	Value string
}

// Log is an event emitted by LOG0..LOG4.
type Log struct {
	Topics []string // 32 raw bytes each
	Data   []byte
}

// Step is one traced instruction, with the stack as it was before execution.
type Step struct {
	PC    int
	Op    byte
	Stack []string // hex, top first, at most 6 items
	Depth int
}

// Result is the outcome of Run. Writes and Logs are empty unless it succeeded.
type Result struct {
	Return   []byte
	Reverted bool   // REVERT was executed; Return holds the reason
	Err      string // exceptional halt, such as an invalid jump
	Writes   []Write
	Logs     []Log
	Steps    int
	Trace    []Step
}

// OK reports whether execution finished normally.
func (r *Result) OK() bool { return !r.Reverted && r.Err == "" }

type machine struct {
	ctx       *Context
	pc        int
	stack     []*u256.Uint
	mem       []byte
	dirty     map[string]string
	order     []string
	transient map[string]string
	res       *Result
	done      bool
}

// AnalyzeJumps returns a bitmap of the valid JUMPDEST positions in code.
func AnalyzeJumps(code string) string {
	bits := make([]byte, (len(code)+7)/8)
	for i := 0; i < len(code); i++ {
		op := code[i]
		if op == 0x5b {
			bits[i/8] |= 1 << uint(i%8)
		} else if op >= 0x60 && op <= 0x7f {
			i += int(op) - 0x5f // skip PUSH data
		}
	}
	return string(bits)
}

// Run executes ctx.Code until it halts.
func Run(ctx *Context) *Result {
	if ctx.Jumps == "" {
		ctx.Jumps = AnalyzeJumps(ctx.Code)
	}
	m := &machine{
		ctx:       ctx,
		dirty:     map[string]string{},
		transient: map[string]string{},
		res:       &Result{},
	}
	for !m.done && m.pc < len(ctx.Code) {
		op := ctx.Code[m.pc]
		if m.res.Steps < ctx.TraceLimit {
			m.trace(op)
		}
		m.res.Steps++
		if len(m.stack) < arity(op) {
			m.fail("stack underflow at " + OpName(op))
			break
		}
		m.step(op)
		if len(m.stack) > maxStack {
			m.fail("stack overflow")
		}
	}
	if !m.res.OK() {
		m.res.Logs = nil
		return m.res
	}
	for _, k := range m.order {
		m.res.Writes = append(m.res.Writes, Write{k, m.dirty[k]})
	}
	return m.res
}

func (m *machine) fail(msg string) {
	m.res.Err = msg
	m.res.Return = nil
	m.done = true
}

func (m *machine) push(v *u256.Uint) { m.stack = append(m.stack, v) }
func (m *machine) pushInt(v uint64)  { m.push(u256.NewUint(v)) }
func (m *machine) pushRaw(s string)  { m.push(new(u256.Uint).SetBytes([]byte(s))) }

func (m *machine) pushBool(b bool) {
	if b {
		m.pushInt(1)
	} else {
		m.pushInt(0)
	}
}

func (m *machine) pop() *u256.Uint {
	v := m.stack[len(m.stack)-1]
	m.stack = m.stack[:len(m.stack)-1]
	return v
}

func (m *machine) step(op byte) {
	next := m.pc + 1
	switch {
	case op >= 0x5f && op <= 0x7f: // PUSH0..PUSH32
		n := int(op) - 0x5f
		data := make([]byte, n) // bytes past the end of code read as zero
		if next < len(m.ctx.Code) {
			end := next + n
			if end > len(m.ctx.Code) {
				end = len(m.ctx.Code)
			}
			copy(data, []byte(m.ctx.Code[next:end]))
		}
		m.push(new(u256.Uint).SetBytes(data))
		next += n
	case op >= 0x80 && op <= 0x8f: // DUP1..DUP16
		m.push(m.stack[len(m.stack)-(int(op)-0x7f)].Clone())
	case op >= 0x90 && op <= 0x9f: // SWAP1..SWAP16
		top := len(m.stack) - 1
		other := top - (int(op) - 0x8f)
		m.stack[top], m.stack[other] = m.stack[other], m.stack[top]
	case op == 0x56: // JUMP
		next = m.jump(m.pop())
	case op == 0x57: // JUMPI
		dest, cond := m.pop(), m.pop()
		if !cond.IsZero() {
			next = m.jump(dest)
		}
	case op >= 0x01 && op <= 0x1d:
		m.arithmetic(op)
	case op >= 0x30 && op <= 0x48:
		m.environment(op)
	case op >= 0xa0 && op <= 0xa4:
		m.log(int(op) - 0xa0)
	default:
		m.system(op)
	}
	if !m.done {
		m.pc = next
	}
}

func (m *machine) jump(dest *u256.Uint) int {
	if dest.IsUint64() && dest.LtUint64(uint64(len(m.ctx.Code))) {
		d := int(dest.Uint64())
		if m.ctx.Jumps[d/8]&(1<<uint(d%8)) != 0 {
			return d
		}
	}
	m.fail("invalid jump destination")
	return m.pc
}

func (m *machine) arithmetic(op byte) {
	a := m.pop()
	if op == 0x15 { // ISZERO
		m.pushBool(a.IsZero())
		return
	}
	if op == 0x19 { // NOT
		m.push(new(u256.Uint).Not(a))
		return
	}
	if op > 0x0b && op < 0x10 {
		m.fail("invalid opcode 0x" + hexByte(op))
		return
	}
	b := m.pop()
	z := new(u256.Uint)
	switch op {
	case 0x01:
		z.Add(a, b)
	case 0x02:
		z.Mul(a, b)
	case 0x03:
		z.Sub(a, b)
	case 0x04:
		z.Div(a, b)
	case 0x05: // SDIV
		z.Div(abs(a), abs(b))
		if (a.Sign() < 0) != (b.Sign() < 0) {
			z = new(u256.Uint).Neg(z)
		}
	case 0x06:
		z.Mod(a, b)
	case 0x07: // SMOD takes the sign of the dividend
		z.Mod(abs(a), abs(b))
		if a.Sign() < 0 {
			z = new(u256.Uint).Neg(z)
		}
	case 0x08:
		z = addMod(a, b, m.pop())
	case 0x09:
		z.MulMod(a, b, m.pop())
	case 0x0a:
		z.Exp(a, b)
	case 0x0b: // SIGNEXTEND
		z = b
		if a.LtUint64(31) {
			n := uint(248 - 8*a.Uint64())
			shifted := new(u256.Uint).Lsh(b, n)
			z = new(u256.Uint).SRsh(shifted, n)
		}
	case 0x10:
		m.pushBool(a.Lt(b))
		return
	case 0x11:
		m.pushBool(a.Gt(b))
		return
	case 0x12:
		m.pushBool(b.Sgt(a))
		return
	case 0x13:
		m.pushBool(a.Sgt(b))
		return
	case 0x14:
		m.pushBool(a.Eq(b))
		return
	case 0x16:
		z.And(a, b)
	case 0x17:
		z.Or(a, b)
	case 0x18:
		z.Xor(a, b)
	case 0x1a:
		z = b.Byte(a)
	case 0x1b: // SHL
		if a.LtUint64(256) {
			z.Lsh(b, uint(a.Uint64()))
		}
	case 0x1c: // SHR
		if a.LtUint64(256) {
			z.Rsh(b, uint(a.Uint64()))
		}
	case 0x1d: // SAR
		if a.LtUint64(256) {
			z.SRsh(b, uint(a.Uint64()))
		} else if b.Sign() < 0 {
			z.SetAllOne()
		}
	default:
		m.fail("invalid opcode 0x" + hexByte(op))
		return
	}
	m.push(z)
}

func (m *machine) environment(op byte) {
	switch op {
	case 0x30:
		m.pushRaw(m.ctx.Address)
	case 0x31, 0x40: // BALANCE, BLOCKHASH: no native value, no block hashes
		m.pop()
		m.pushInt(0)
	case 0x32:
		m.pushRaw(m.ctx.Origin)
	case 0x33:
		m.pushRaw(m.ctx.Caller)
	case 0x34, 0x3a, 0x3d, 0x41, 0x44, 0x47, 0x48:
		// No native value, gas price, return data, block producer or randomness.
		m.pushInt(0)
	case 0x35: // CALLDATALOAD
		m.push(new(u256.Uint).SetBytes(window(m.ctx.Input, m.pop(), 32)))
	case 0x36:
		m.pushInt(uint64(len(m.ctx.Input)))
	case 0x37: // CALLDATACOPY
		m.copyToMemory(m.ctx.Input)
	case 0x38:
		m.pushInt(uint64(len(m.ctx.Code)))
	case 0x39: // CODECOPY
		m.copyToMemory([]byte(m.ctx.Code))
	case 0x3b: // EXTCODESIZE
		if m.isSelf(m.pop()) {
			m.pushInt(uint64(len(m.ctx.Code)))
		} else {
			m.pushInt(0)
		}
	case 0x3f: // EXTCODEHASH
		if m.isSelf(m.pop()) {
			sum := keccak256.Sum256([]byte(m.ctx.Code))
			m.push(new(u256.Uint).SetBytes(sum[:]))
		} else {
			m.pushInt(0)
		}
	case 0x3e: // RETURNDATACOPY: return data is always empty
		_, src, n := m.pop(), m.pop(), m.pop()
		if !src.IsZero() || !n.IsZero() {
			m.fail("return data out of bounds")
		}
	case 0x42:
		m.pushInt(uint64(m.ctx.Timestamp))
	case 0x43:
		m.pushInt(uint64(m.ctx.Number))
	case 0x45: // GASLIMIT: a constant, like GAS
		m.pushInt(gasLimit)
	case 0x46:
		m.pushInt(m.ctx.ChainID)
	default:
		m.fail("unsupported opcode " + OpName(op))
	}
}

// isSelf reports whether addr is the running contract, once it has code.
// Other accounts have no code here: contracts cannot reach each other.
func (m *machine) isSelf(addr *u256.Uint) bool {
	return !m.ctx.Creating && string(Word(addr)[12:]) == m.ctx.Address
}

func (m *machine) system(op byte) {
	switch op {
	case 0x00: // STOP
		m.done = true
	case 0x20: // KECCAK256
		off, n := m.pop(), m.pop()
		if data, ok := m.region(off, n); ok {
			sum := keccak256.Sum256(data)
			m.push(new(u256.Uint).SetBytes(sum[:]))
		}
	case 0x50: // POP
		m.pop()
	case 0x51: // MLOAD
		if data, ok := m.region(m.pop(), u256.NewUint(32)); ok {
			m.push(new(u256.Uint).SetBytes(data))
		}
	case 0x52: // MSTORE
		off, v := m.pop(), m.pop()
		if data, ok := m.region(off, u256.NewUint(32)); ok {
			putWord(data, v)
		}
	case 0x53: // MSTORE8
		off, v := m.pop(), m.pop()
		if data, ok := m.region(off, u256.NewUint(1)); ok {
			data[0] = byte(v.Uint64())
		}
	case 0x54: // SLOAD
		key := string(Word(m.pop()))
		v, ok := m.dirty[key]
		if !ok && m.ctx.Load != nil {
			v = m.ctx.Load(key)
		}
		m.pushRaw(v)
	case 0x55: // SSTORE
		key, v := string(Word(m.pop())), trimmed(m.pop())
		if _, ok := m.dirty[key]; !ok {
			m.order = append(m.order, key)
		}
		m.dirty[key] = v
	case 0x58: // PC
		m.pushInt(uint64(m.pc))
	case 0x59: // MSIZE
		m.pushInt(uint64(len(m.mem)))
	case 0x5a: // GAS: the GnoVM does the metering, so report plenty
		m.pushInt(1 << 40)
	case 0x5b: // JUMPDEST
	case 0x5c: // TLOAD
		m.pushRaw(m.transient[string(Word(m.pop()))])
	case 0x5d: // TSTORE
		key := string(Word(m.pop()))
		m.transient[key] = trimmed(m.pop())
	case 0x5e: // MCOPY
		dst, src, n := m.pop(), m.pop(), m.pop()
		from, ok := m.region(src, n)
		if !ok {
			return
		}
		tmp := append([]byte{}, from...)
		if to, ok := m.region(dst, n); ok {
			copy(to, tmp)
		}
	case 0xf3, 0xfd: // RETURN, REVERT
		off, n := m.pop(), m.pop()
		if data, ok := m.region(off, n); ok {
			m.res.Return = append([]byte{}, data...)
			m.res.Reverted = op == 0xfd
			m.done = true
		}
	case 0xfe:
		m.fail("INVALID opcode executed")
	default:
		m.fail("unsupported opcode " + OpName(op))
	}
}

func (m *machine) log(topics int) {
	off, n := m.pop(), m.pop()
	l := Log{}
	for i := 0; i < topics; i++ {
		l.Topics = append(l.Topics, string(Word(m.pop())))
	}
	if data, ok := m.region(off, n); ok {
		l.Data = append([]byte{}, data...)
		m.res.Logs = append(m.res.Logs, l)
	}
}

// region returns mem[off:off+n], growing memory in 32-byte words as needed.
func (m *machine) region(off, n *u256.Uint) ([]byte, bool) {
	if n.IsZero() {
		return nil, true
	}
	if !off.LtUint64(maxMemory) || !n.LtUint64(maxMemory) {
		m.fail("memory limit exceeded")
		return nil, false
	}
	start := int(off.Uint64())
	end := start + int(n.Uint64())
	if end > maxMemory {
		m.fail("memory limit exceeded")
		return nil, false
	}
	if end > len(m.mem) {
		m.mem = append(m.mem, make([]byte, (end+31)/32*32-len(m.mem))...)
	}
	return m.mem[start:end], true
}

func (m *machine) copyToMemory(src []byte) {
	dst, off, n := m.pop(), m.pop(), m.pop()
	if to, ok := m.region(dst, n); ok {
		copy(to, window(src, off, len(to)))
	}
}

// window returns n bytes of data from off, zero padded past the end.
func window(data []byte, off *u256.Uint, n int) []byte {
	out := make([]byte, n)
	if off.LtUint64(uint64(len(data))) {
		copy(out, data[int(off.Uint64()):])
	}
	return out
}

func abs(v *u256.Uint) *u256.Uint {
	if v.Sign() < 0 {
		return new(u256.Uint).Neg(v)
	}
	return v
}

func addMod(a, b, n *u256.Uint) *u256.Uint {
	if n.IsZero() {
		return new(u256.Uint)
	}
	x := new(u256.Uint).Mod(a, n)
	y := new(u256.Uint).Mod(b, n)
	sum, overflow := new(u256.Uint).AddOverflow(x, y)
	if overflow || sum.Gte(n) {
		return new(u256.Uint).Sub(sum, n)
	}
	return sum
}

func putWord(dst []byte, v *u256.Uint) {
	binary.BigEndian.PutUint64(dst[0:8], new(u256.Uint).Rsh(v, 192).Uint64())
	binary.BigEndian.PutUint64(dst[8:16], new(u256.Uint).Rsh(v, 128).Uint64())
	binary.BigEndian.PutUint64(dst[16:24], new(u256.Uint).Rsh(v, 64).Uint64())
	binary.BigEndian.PutUint64(dst[24:32], v.Uint64())
}

// Word returns v as 32 big-endian bytes.
func Word(v *u256.Uint) []byte {
	out := make([]byte, 32)
	putWord(out, v)
	return out
}

func trimmed(v *u256.Uint) string {
	w := Word(v)
	i := 0
	for i < 32 && w[i] == 0 {
		i++
	}
	return string(w[i:])
}

func (m *machine) trace(op byte) {
	s := Step{PC: m.pc, Op: op, Depth: len(m.stack)}
	for i := len(m.stack) - 1; i >= 0 && len(s.Stack) < 6; i-- {
		h := hexString([]byte(trimmed(m.stack[i])))
		if h == "" {
			h = "0"
		}
		s.Stack = append(s.Stack, h)
	}
	m.res.Trace = append(m.res.Trace, s)
}

// arity is the number of stack items op needs.
func arity(op byte) int {
	switch {
	case op >= 0x80 && op <= 0x8f:
		return int(op) - 0x7f
	case op >= 0x90 && op <= 0x9f:
		return int(op) - 0x8e
	case op >= 0xa0 && op <= 0xa4:
		return int(op) - 0xa0 + 2
	}
	switch op {
	case 0x08, 0x09, 0x37, 0x39, 0x3e, 0x5e:
		return 3
	case 0x15, 0x19, 0x31, 0x35, 0x3b, 0x3f, 0x40, 0x50, 0x51, 0x54, 0x56, 0x5c:
		return 1
	case 0x20, 0x52, 0x53, 0x55, 0x57, 0x5d, 0xf3, 0xfd:
		return 2
	}
	if (op >= 0x01 && op <= 0x0b) || (op >= 0x10 && op <= 0x1d) {
		return 2
	}
	if op > 0x0b && op < 0x10 {
		return 1 // invalid; arithmetic pops one item before failing
	}
	return 0
}

var opNames = map[byte]string{
	0x00: "STOP", 0x01: "ADD", 0x02: "MUL", 0x03: "SUB", 0x04: "DIV", 0x05: "SDIV",
	0x06: "MOD", 0x07: "SMOD", 0x08: "ADDMOD", 0x09: "MULMOD", 0x0a: "EXP", 0x0b: "SIGNEXTEND",
	0x10: "LT", 0x11: "GT", 0x12: "SLT", 0x13: "SGT", 0x14: "EQ", 0x15: "ISZERO", 0x16: "AND",
	0x17: "OR", 0x18: "XOR", 0x19: "NOT", 0x1a: "BYTE", 0x1b: "SHL", 0x1c: "SHR", 0x1d: "SAR",
	0x20: "KECCAK256", 0x30: "ADDRESS", 0x31: "BALANCE", 0x32: "ORIGIN", 0x33: "CALLER",
	0x34: "CALLVALUE", 0x35: "CALLDATALOAD", 0x36: "CALLDATASIZE", 0x37: "CALLDATACOPY",
	0x38: "CODESIZE", 0x39: "CODECOPY", 0x3a: "GASPRICE", 0x3b: "EXTCODESIZE", 0x3c: "EXTCODECOPY",
	0x3d: "RETURNDATASIZE", 0x3e: "RETURNDATACOPY", 0x3f: "EXTCODEHASH", 0x40: "BLOCKHASH",
	0x41: "COINBASE", 0x42: "TIMESTAMP", 0x43: "NUMBER", 0x44: "PREVRANDAO", 0x45: "GASLIMIT",
	0x46: "CHAINID", 0x47: "SELFBALANCE", 0x48: "BASEFEE", 0x50: "POP", 0x51: "MLOAD",
	0x52: "MSTORE", 0x53: "MSTORE8", 0x54: "SLOAD", 0x55: "SSTORE", 0x56: "JUMP", 0x57: "JUMPI",
	0x58: "PC", 0x59: "MSIZE", 0x5a: "GAS", 0x5b: "JUMPDEST", 0x5c: "TLOAD", 0x5d: "TSTORE",
	0x5e: "MCOPY", 0xf0: "CREATE", 0xf1: "CALL", 0xf2: "CALLCODE", 0xf3: "RETURN",
	0xf4: "DELEGATECALL", 0xf5: "CREATE2", 0xfa: "STATICCALL", 0xfd: "REVERT", 0xfe: "INVALID",
	0xff: "SELFDESTRUCT",
}

// OpName returns the mnemonic of op.
func OpName(op byte) string {
	switch {
	case op >= 0x5f && op <= 0x7f:
		return "PUSH" + strconv.Itoa(int(op)-0x5f)
	case op >= 0x80 && op <= 0x8f:
		return "DUP" + strconv.Itoa(int(op)-0x7f)
	case op >= 0x90 && op <= 0x9f:
		return "SWAP" + strconv.Itoa(int(op)-0x8f)
	case op >= 0xa0 && op <= 0xa4:
		return "LOG" + strconv.Itoa(int(op)-0xa0)
	}
	if name, ok := opNames[op]; ok {
		return name
	}
	return "0x" + hexByte(op)
}
