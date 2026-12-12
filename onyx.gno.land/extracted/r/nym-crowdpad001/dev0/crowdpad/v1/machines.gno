package crowdpad

import (
	"strconv"

	chip8 "gno.land/p/nym-crowdpad001/dev0/chip8/v0"
)

// New creates a private machine running ROM romID, owned by the caller, and
// boots it: it runs up to DefaultCycles cycles, stopping early if the ROM
// waits for a key or halts, so the new machine already shows its first
// frame. Returns the machine id. Each address owns at most 4 machines (New
// and Fork alike); Reset reuses a machine without a new deposit.
func New(cur realm, romID string) string {
	who := caller(cur)
	r := mustRom(romID)
	if r.Hidden {
		panic("crowdpad: ROM " + r.ID + " is hidden by the admin")
	}
	mustRunnable(r, who)
	ids := ownerIDs(who)
	if len(ids) >= MaxMachinesPerAddress {
		panic("crowdpad: " + who.String() + " already owns " + strconv.Itoa(len(ids)) +
			" machines (the cap); Reset one to load another ROM")
	}
	nextMachine++
	b := &Box{
		ID:      strconv.FormatUint(nextMachine, 10),
		Owner:   who,
		Created: height(),
	}
	boot(b, r, who)
	r.Plays++
	machines.Set(key(b.ID), b)
	byOwner.Set(who.String(), withID(ids, b.ID))
	markLatest(b)
	return b.ID
}

// Press holds key (0-15) down on machine id for a hold window of
// min(cycles, 6 frames), releases it, and runs the rest of the batch:
// cycles CHIP-8 cycles in one transaction (1 to MaxCycles). Owner only.
// A key the program reaches FX0A for completes on release; a key pressed
// while the program is busy stays visible to EX9E/EXA1 polls for the whole
// hold. On a Halted or Trapped machine it panics: Reset it first.
func Press(cur realm, id string, key, cycles int) {
	who := caller(cur)
	b := mustBox(id)
	sh := isShared(b)
	if !sh {
		mustOwn(b, who)
	}
	if key < 0 || key > 15 {
		panic("crowdpad: key must be 0-15 (hex keypad 0-F), got " + strconv.Itoa(key))
	}
	checkCycles(cycles)
	m := b.machine()
	if sh {
		mustSharedPress(b, m, who, cycles)
	} else {
		mustRunning(b, m)
	}
	b.Prev = packFB(m.FB)
	used, st := m.Press(uint8(key), int64(cycles))
	b.save(m)
	touch(b, who, used, st)
	finish(b, m, who)
}

// Run advances machine id by up to cycles cycles with no key held (1 to
// MaxCycles). Owner only. Use it to resume after OUT OF FUEL. Panics on a
// Halted or Trapped machine.
func Run(cur realm, id string, cycles int) {
	who := caller(cur)
	b := mustBox(id)
	if isShared(b) {
		panic("crowdpad: no Run on the shared arcade (anyone could burn its fuel with no key): press a key instead")
	}
	mustOwn(b, who)
	checkCycles(cycles)
	m := b.machine()
	mustRunning(b, m)
	b.Prev = packFB(m.FB)
	used, st := m.Run(int64(cycles))
	b.save(m)
	touch(b, who, used, st)
	finish(b, m, who)
}

// Reset reloads machine id in place: the same ROM when romID is "", or ROM
// romID. It zeroes the afterglow, the move count, the fork lineage and the
// key echo, reseeds CXNN from the ROM it loads, and boots like New. Owner
// only; no new deposit. The shared arcade is the exception: anyone may reset
// it once it is Halted or Trapped, but only to the ROM it already runs (the
// admin re-points it with SetShared).
func Reset(cur realm, id, romID string) {
	who := caller(cur)
	b := mustBox(id)
	if isShared(b) {
		if !stopped(b.machine()) {
			panic("crowdpad: the shared arcade is still running: Reset opens once it is HALTED or TRAPPED")
		}
		if romID != "" && romID != b.RomID {
			panic("crowdpad: the shared arcade can only be reset to its current ROM " + b.RomID + "; the admin re-points it with SetShared")
		}
		if r := romOf(b); r == nil || r.Hidden {
			panic("crowdpad: the admin hid the shared arcade's ROM; it waits for a new SetShared")
		}
	} else {
		mustOwn(b, who)
	}
	if romID == "" {
		romID = b.RomID
	}
	r := mustRom(romID)
	if r.ID != b.RomID {
		if r.Hidden {
			panic("crowdpad: ROM " + r.ID + " is hidden by the admin")
		}
		mustRunnable(r, who)
	}
	b.Moves = 0
	b.Forks = 0
	b.ForkedFrom = ""
	b.Scored = false
	boot(b, r, who)
	markLatest(b)
}

// Fork copies machine id, exactly as it stands (memory, registers, screen,
// timers, CXNN state, afterglow and move count), into a machine the caller
// owns: a new one when into is "" (counts toward the cap of 4), or over one
// of the caller's own machines when into is its id (no new deposit). Anyone
// may fork any machine running a reviewed ROM (an unreviewed ROM's machines
// only by its uploader). The fork's frame hash equals the source's. Returns
// the id of the fork.
func Fork(cur realm, id, into string) string {
	who := caller(cur)
	src := mustBox(id)
	r := mustRom(src.RomID)
	if r.Hidden {
		panic("crowdpad: ROM " + r.ID + " is hidden by the admin; its machines cannot be forked")
	}
	mustRunnable(r, who)
	var dst *Box
	if into == "" {
		ids := ownerIDs(who)
		if len(ids) >= MaxMachinesPerAddress {
			panic("crowdpad: " + who.String() + " already owns " + strconv.Itoa(len(ids)) +
				" machines (the cap); fork over one of them with into=<its id>")
		}
		nextMachine++
		dst = &Box{ID: strconv.FormatUint(nextMachine, 10), Owner: who}
		machines.Set(key(dst.ID), dst)
		byOwner.Set(who.String(), withID(ids, dst.ID))
	} else {
		dst = mustBox(into)
		if dst == src {
			panic("crowdpad: cannot fork machine " + src.ID + " over itself")
		}
		mustOwn(dst, who)
	}
	// Only a fork into a NEW machine counts: it costs the forker a deposit and one of its 4 slots, and machines are
	// never deleted, so one address can add at most 4 forks to the counters in total. Forking over one of your own
	// machines (play on from a different position) reuses a slot and does not count.
	counted := into == ""
	dst.RomID = src.RomID
	f := src.machine().Fork()
	dst.save(&f)
	dst.Prev = append([]byte(nil), src.Prev...)
	dst.Created = height()
	dst.LastTx = height()
	dst.LastBy = who
	dst.LastUsed = 0
	dst.LastStatus = src.LastStatus
	dst.Moves = src.Moves
	dst.Forks = 0
	dst.ForkedFrom = src.ID
	dst.Scored = false
	if counted {
		src.Forks++
	}
	markLatest(dst)
	return dst.ID
}

// boot loads r into b, clears its history and runs the first batch.
func boot(b *Box, r *Rom, who address) {
	q, err := chip8.Profile(r.Profile)
	if err != nil {
		panic("crowdpad: " + err.Error())
	}
	m := new(chip8.Machine)
	if err := m.Load(r.Bytes, q, 0); err != nil {
		panic("crowdpad: " + err.Error())
	}
	b.RomID = r.ID
	b.Prev = nil
	used, st := m.Run(defaultCycles)
	b.save(m)
	b.LastTx = height()
	b.LastBy = who
	b.LastUsed = used
	b.LastStatus = st
	finish(b, m, who) // a ROM can finish inside its first batch
}

// mustRunnable: an unreviewed ROM runs only for its uploader and the admin.
func mustRunnable(r *Rom, who address) {
	if !r.Reviewed && who != r.Uploader && who != admin {
		panic("crowdpad: ROM " + r.ID + " is unreviewed: only its uploader and the admin can run it until the admin reviews it")
	}
}

func checkCycles(n int) {
	if n < 1 || n > maxCycles {
		panic("crowdpad: cycles must be 1-" + strconv.Itoa(maxCycles) + " (default " +
			strconv.Itoa(defaultCycles) + "), got " + strconv.Itoa(n))
	}
}

// mustRunning refuses a Press or Run on a stopped private machine: the tx
// would change nothing, so it reverts with the reason instead of succeeding.
func mustRunning(b *Box, m *chip8.Machine) {
	if stopped(m) {
		panic("crowdpad: machine " + b.ID + " is " + stateWord(b, m) + ": keys do nothing until its owner resets it (Reset reloads the ROM, or loads another)")
	}
}

// stopped reports a Halted or Trapped machine.
func stopped(m *chip8.Machine) bool {
	return m.State == chip8.Halted || m.State == chip8.Trapped
}

func touch(b *Box, who address, used int64, st chip8.Status) {
	b.LastTx = height()
	b.LastBy = who
	b.LastUsed = used
	b.LastStatus = st
	b.Moves++
	markLatest(b)
}
