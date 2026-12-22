package chip8

var opcodes = [35]string{
	"0NNN", "00E0", "00EE", "1NNN", "2NNN", "3XNN", "4XNN", "5XY0", "6XNN", "7XNN",
	"8XY0", "8XY1", "8XY2", "8XY3", "8XY4", "8XY5", "8XY6", "8XY7", "8XYE", "9XY0",
	"ANNN", "BNNN", "CXNN", "DXYN", "EX9E", "EXA1", "FX07", "FX0A", "FX15", "FX18",
	"FX1E", "FX29", "FX33", "FX55", "FX65",
}

// Opcodes returns the 35 CHIP-8 opcode patterns this package decodes, in
// the conventional order (a fresh copy). 0NNN is decoded and refused with
// FaultMachineCode, as Octo does; the other 34 execute.
func Opcodes() []string {
	out := make([]string, len(opcodes))
	copy(out, opcodes[:])
	return out
}

// Class returns the opcode pattern op belongs to ("8XY4", "DXYN", ...), or
// "" if op is not a CHIP-8 opcode. BNNN is reported as "BNNN" whatever
// Quirks.JumpVX says.
func Class(op uint16) string {
	n := op & 0x000F
	nn := op & 0x00FF
	switch op >> 12 {
	case 0x0:
		switch op {
		case 0x00E0:
			return "00E0"
		case 0x00EE:
			return "00EE"
		}
		return "0NNN"
	case 0x1:
		return "1NNN"
	case 0x2:
		return "2NNN"
	case 0x3:
		return "3XNN"
	case 0x4:
		return "4XNN"
	case 0x5:
		if n == 0 {
			return "5XY0"
		}
	case 0x6:
		return "6XNN"
	case 0x7:
		return "7XNN"
	case 0x8:
		switch n {
		case 0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0x7:
			return "8XY" + string(hexDigits[n])
		case 0xE:
			return "8XYE"
		}
	case 0x9:
		if n == 0 {
			return "9XY0"
		}
	case 0xA:
		return "ANNN"
	case 0xB:
		return "BNNN"
	case 0xC:
		return "CXNN"
	case 0xD:
		return "DXYN"
	case 0xE:
		switch nn {
		case 0x9E:
			return "EX9E"
		case 0xA1:
			return "EXA1"
		}
	case 0xF:
		switch nn {
		case 0x07, 0x0A, 0x15, 0x18, 0x1E, 0x29, 0x33, 0x55, 0x65:
			return "FX" + hex2(uint8(nn))
		}
	}
	return ""
}

const hexDigits = "0123456789ABCDEF"

func hex1(v uint8) string { return string(hexDigits[v&0x0F]) }

func hex2(v uint8) string { return string([]byte{hexDigits[v>>4], hexDigits[v&0x0F]}) }

func hex3(v uint16) string {
	return string([]byte{hexDigits[(v>>8)&0x0F], hexDigits[(v>>4)&0x0F], hexDigits[v&0x0F]})
}

// Hex4 formats a 16-bit word as four upper-case hex digits.
func Hex4(v uint16) string {
	return string([]byte{hexDigits[v>>12], hexDigits[(v>>8)&0x0F], hexDigits[(v>>4)&0x0F], hexDigits[v&0x0F]})
}

// Disasm returns a one-line mnemonic for op in the classic Cowgod style
// ("LD V1, 0x05", "DRW V0, V1, 5"). Words that are not CHIP-8 opcodes come
// back as data: "DW 0xABCD".
func Disasm(op uint16) string {
	x := "V" + hex1(uint8(op>>8))
	y := "V" + hex1(uint8(op>>4))
	nn := "0x" + hex2(uint8(op))
	nnn := "0x" + hex3(op&0x0FFF)
	switch Class(op) {
	case "00E0":
		return "CLS"
	case "00EE":
		return "RET"
	case "0NNN":
		return "SYS " + nnn
	case "1NNN":
		return "JP " + nnn
	case "2NNN":
		return "CALL " + nnn
	case "3XNN":
		return "SE " + x + ", " + nn
	case "4XNN":
		return "SNE " + x + ", " + nn
	case "5XY0":
		return "SE " + x + ", " + y
	case "6XNN":
		return "LD " + x + ", " + nn
	case "7XNN":
		return "ADD " + x + ", " + nn
	case "8XY0":
		return "LD " + x + ", " + y
	case "8XY1":
		return "OR " + x + ", " + y
	case "8XY2":
		return "AND " + x + ", " + y
	case "8XY3":
		return "XOR " + x + ", " + y
	case "8XY4":
		return "ADD " + x + ", " + y
	case "8XY5":
		return "SUB " + x + ", " + y
	case "8XY6":
		return "SHR " + x + ", " + y
	case "8XY7":
		return "SUBN " + x + ", " + y
	case "8XYE":
		return "SHL " + x + ", " + y
	case "9XY0":
		return "SNE " + x + ", " + y
	case "ANNN":
		return "LD I, " + nnn
	case "BNNN":
		return "JP V0, " + nnn
	case "CXNN":
		return "RND " + x + ", " + nn
	case "DXYN":
		return "DRW " + x + ", " + y + ", " + hex1(uint8(op))
	case "EX9E":
		return "SKP " + x
	case "EXA1":
		return "SKNP " + x
	case "FX07":
		return "LD " + x + ", DT"
	case "FX0A":
		return "LD " + x + ", K"
	case "FX15":
		return "LD DT, " + x
	case "FX18":
		return "LD ST, " + x
	case "FX1E":
		return "ADD I, " + x
	case "FX29":
		return "LD F, " + x
	case "FX33":
		return "LD B, " + x
	case "FX55":
		return "LD [I], " + x
	case "FX65":
		return "LD " + x + ", [I]"
	}
	return "DW 0x" + Hex4(op)
}

// OpAt returns the 16-bit word at addr (big-endian, addresses wrap modulo 4096).
func (m *Machine) OpAt(addr uint16) uint16 {
	a := addr & 0x0FFF
	return uint16(m.Mem[a])<<8 | uint16(m.Mem[(a+1)&0x0FFF])
}
