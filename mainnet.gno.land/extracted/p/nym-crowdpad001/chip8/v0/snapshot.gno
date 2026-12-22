package chip8

import "errors"

// snapshotVersion is the first byte of every snapshot.
const snapshotVersion = 1

// SnapshotSize is the exact length of a Snapshot.
const SnapshotSize = 1 + MemSize + 16 + 2 + 2 + StackDepth*2 + 1 + 1 + 1 + Height*8 + 2 + 1 + 1 + 8 + 4 + 8 + 1 + 1 + 1 + 1 + 2 + 1 + 2

// Snapshot encodes the whole machine as SnapshotSize bytes (big-endian,
// fixed layout). Restore(Snapshot()) gives back an identical machine.
func (m *Machine) Snapshot() []byte {
	b := make([]byte, 0, SnapshotSize)
	b = append(b, snapshotVersion)
	b = append(b, m.Mem[:]...)
	b = append(b, m.V[:]...)
	b = put16(b, m.I)
	b = put16(b, m.PC)
	for i := 0; i < StackDepth; i++ {
		b = put16(b, m.Stack[i])
	}
	b = append(b, m.SP, m.DT, m.ST)
	for r := 0; r < Height; r++ {
		b = put64(b, m.FB[r])
	}
	b = put16(b, m.Keys)
	b = append(b, byte(m.Wait), byte(m.WaitKey))
	b = put64(b, m.Cycle)
	b = put32(b, m.Idle)
	b = put64(b, m.Seed)
	b = append(b, byte(m.LastKey), boolByte(m.KeyRead), byte(m.State), byte(m.Fault))
	b = put16(b, m.FaultPC)
	var flags byte
	for i, f := range [6]bool{m.Q.VFReset, m.Q.MemIncI, m.Q.DisplayWait, m.Q.Clipping, m.Q.ShiftVY, m.Q.JumpVX} {
		if f {
			flags |= 1 << uint(i)
		}
	}
	b = append(b, flags)
	b = put16(b, m.Q.CyclesPerFrame)
	return b
}

// Restore replaces m with the machine encoded in b. It validates the
// layout and every field range first and leaves m untouched on error.
func (m *Machine) Restore(b []byte) error {
	if len(b) != SnapshotSize {
		return errors.New("chip8: snapshot has the wrong length")
	}
	if b[0] != snapshotVersion {
		return errors.New("chip8: unknown snapshot version")
	}
	var n Machine
	p := 1
	copy(n.Mem[:], b[p:p+MemSize])
	p += MemSize
	copy(n.V[:], b[p:p+16])
	p += 16
	n.I, p = get16(b, p)
	n.PC, p = get16(b, p)
	for i := 0; i < StackDepth; i++ {
		n.Stack[i], p = get16(b, p)
		if n.Stack[i] > 0x0FFF {
			return errors.New("chip8: snapshot stack entry above 0xFFF")
		}
	}
	n.SP, n.DT, n.ST = b[p], b[p+1], b[p+2]
	p += 3
	for r := 0; r < Height; r++ {
		n.FB[r], p = get64(b, p)
	}
	n.Keys, p = get16(b, p)
	n.Wait, n.WaitKey = int8(b[p]), int8(b[p+1])
	p += 2
	n.Cycle, p = get64(b, p)
	var idle uint64
	idle, p = getN(b, p, 4)
	n.Idle = uint32(idle)
	n.Seed, p = get64(b, p)
	n.LastKey = int8(b[p])
	kr := b[p+1]
	n.State = Status(b[p+2])
	n.Fault = Fault(b[p+3])
	p += 4
	n.FaultPC, p = get16(b, p)
	flags := b[p]
	p++
	n.Q.CyclesPerFrame, p = get16(b, p)
	switch {
	case n.SP > StackDepth:
		return errors.New("chip8: snapshot stack pointer out of range")
	case n.Wait < NoKey || n.Wait > 15, n.WaitKey < NoKey || n.WaitKey > 15, n.LastKey < NoKey || n.LastKey > 15:
		return errors.New("chip8: snapshot key field out of range")
	case n.Wait == NoKey && n.WaitKey != NoKey:
		return errors.New("chip8: snapshot latched key without a wait")
	case kr > 1, flags > 0x3F:
		return errors.New("chip8: snapshot flag byte out of range")
	case n.State != Running && n.State != Halted && n.State != Trapped:
		return errors.New("chip8: snapshot state out of range")
	case n.Fault > FaultNotLoaded, (n.Fault != FaultNone) != (n.State == Trapped):
		return errors.New("chip8: snapshot fault inconsistent with state")
	case n.PC > 0x0FFF, n.FaultPC > 0x0FFF:
		return errors.New("chip8: snapshot PC above 0xFFF")
	case n.Seed == 0:
		return errors.New("chip8: snapshot CXNN seed is 0")
	case n.Q.CyclesPerFrame == 0:
		return errors.New("chip8: snapshot CyclesPerFrame is 0")
	case uint64(n.Idle) >= uint64(n.Q.CyclesPerFrame):
		return errors.New("chip8: snapshot idle exceeds one frame")
	}
	n.KeyRead = kr == 1
	n.Q.VFReset = flags&0x01 != 0
	n.Q.MemIncI = flags&0x02 != 0
	n.Q.DisplayWait = flags&0x04 != 0
	n.Q.Clipping = flags&0x08 != 0
	n.Q.ShiftVY = flags&0x10 != 0
	n.Q.JumpVX = flags&0x20 != 0
	*m = n
	return nil
}

func put16(b []byte, v uint16) []byte { return append(b, byte(v>>8), byte(v)) }

func put32(b []byte, v uint32) []byte {
	return append(b, byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

func put64(b []byte, v uint64) []byte {
	return append(b, byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32), byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

func getN(b []byte, p, n int) (uint64, int) {
	var v uint64
	for i := 0; i < n; i++ {
		v = v<<8 | uint64(b[p+i])
	}
	return v, p + n
}

func get16(b []byte, p int) (uint16, int) {
	v, p := getN(b, p, 2)
	return uint16(v), p
}

func get64(b []byte, p int) (uint64, int) {
	return getN(b, p, 8)
}
