package crowdpad

import (
	"chain"
	"strconv"

	chip8 "gno.land/p/nym-crowdpad001/dev0/chip8/v0"
)

// --- shared arcade ---

// SetShared is the admin's switch for the shared arcade: one machine anyone
// can Press (SetCooldown blocks between one address's presses, at most
// DefaultCycles per press, no Run). With no shared machine yet it creates one
// running ROM romID, owned by the realm itself, so nobody can fork over it or
// reset it to another ROM; with one, it re-points it in place (history,
// afterglow and moves cleared). The ROM must be reviewed and not hidden.
// Returns the shared machine's id.
func SetShared(cur realm, romID string) string {
	who := caller(cur)
	mustAdmin(who, "SetShared")
	r := mustRom(romID)
	if r.Hidden || !r.Reviewed {
		panic("crowdpad: ROM " + r.ID + " must be reviewed and not hidden to run as the shared arcade")
	}
	var b *Box
	if shared != "" {
		b = mustBox(shared)
	} else {
		nextMachine++
		b = &Box{ID: strconv.FormatUint(nextMachine, 10), Owner: chain.PackageAddress(self), Created: height()}
		machines.Set(key(b.ID), b)
		shared = b.ID
	}
	b.Moves = 0
	b.Forks = 0
	b.ForkedFrom = ""
	b.Scored = false
	boot(b, r, who)
	markLatest(b)
	return b.ID
}

// SetCooldown sets how many blocks one address must wait between presses on
// the shared arcade (0-1000, default 2). Admin only.
func SetCooldown(cur realm, blocks int) {
	mustAdmin(caller(cur), "SetCooldown")
	if blocks < 0 || blocks > maxCooldown {
		panic("crowdpad: cooldown must be 0-" + strconv.Itoa(maxCooldown) + " blocks, got " + strconv.Itoa(blocks))
	}
	cooldown = int64(blocks)
}

// SetExhibit chooses the machine the home page opens on. It must be owned by
// the admin, so nobody else can advance it: visitors fork the exhibit to try
// a different move. Admin only.
func SetExhibit(cur realm, id string) {
	mustAdmin(caller(cur), "SetExhibit")
	b := mustBox(id)
	if b.Owner != admin {
		panic("crowdpad: the exhibit must be a machine the admin owns (so only the admin can advance it); machine " + id + " is owned by " + b.Owner.String())
	}
	exhibit = b.ID
}

// SetTeam marks (on = true) or unmarks an address as the team's own: its
// score-board entries are labelled "(team)" and never count as outside
// players. The admin is always team. Admin only.
func SetTeam(cur realm, addr address, on bool) {
	mustAdmin(caller(cur), "SetTeam")
	if !addr.IsValid() {
		panic("crowdpad: SetTeam needs a valid address, got " + strconv.Quote(clip(addr.String(), 50)))
	}
	if on {
		team.Set(addr.String(), true)
	} else {
		team.Remove(addr.String())
	}
}

// IsTeam reports whether addr is the admin or an address marked with SetTeam.
func IsTeam(addr address) bool { return addr == admin || team.Has(addr.String()) }

// SharedID returns the shared arcade's machine id, or "".
func SharedID() string { return shared }

// ExhibitID returns the exhibit machine's id, or "".
func ExhibitID() string { return exhibit }

// Cooldown returns the blocks between one address's presses on the shared arcade.
func Cooldown() int { return int(cooldown) }

func mustAdmin(who address, what string) {
	if who != admin {
		panic("crowdpad: only the admin can call " + what)
	}
}

func isShared(b *Box) bool { return shared != "" && b.ID == shared }

// mustSharedPress is every rule of a Press on the shared arcade that is not
// about the key: batch size, running state, per-address cooldown. It records
// the press time, so a tx that panics later leaves no trace (it reverts).
func mustSharedPress(b *Box, m *chip8.Machine, who address, cycles int) {
	if r := romOf(b); r == nil || r.Hidden {
		panic("crowdpad: the admin hid the shared arcade's ROM; it waits for a new SetShared")
	}
	if cycles > defaultCycles {
		panic("crowdpad: the shared arcade takes at most " + strconv.Itoa(defaultCycles) + " cycles per press, got " + strconv.Itoa(cycles))
	}
	if stopped(m) {
		panic("crowdpad: the shared arcade is " + m.State.String() + ": reset it first (anyone can Reset it)")
	}
	if v := lastShared.Get(who.String()); v != nil {
		if left := v.(int64) + cooldown - height(); left > 0 {
			panic("crowdpad: slow down: " + strconv.FormatInt(left, 10) + " more block(s) until " + who.String() + " can press the shared arcade again")
		}
	}
	lastShared.Set(who.String(), height())
}

// --- score board (spec A24) ---

// finish records a score when the tx that just ran (New, Reset, SetShared,
// Press or Run) finished the machine: it is Halted with V0 = 1. The score is
// V1 (higher is better), credited to the address that sent the tx, once per
// machine (Fork and Reset clear the flag; a fork of a finished machine is
// Halted until Reset). It is recorded whatever the ROM's review state; a
// board shows only while its ROM is reviewed and not hidden (boardVisible).
func finish(b *Box, m *chip8.Machine, who address) {
	if b.Scored || m.State != chip8.Halted || m.V[0] != 1 {
		return
	}
	if romOf(b) == nil {
		return
	}
	b.Scored = true
	record(b.RomID, &Score{Addr: who, Value: int(m.V[1]), Moves: b.Moves, Machine: b.ID, Height: height()})
}

// boardVisible: a ROM's board is shown (pages and Scoreboard) only while the
// ROM is reviewed and not hidden.
func boardVisible(r *Rom) bool { return r != nil && r.Reviewed && !r.Hidden }

// onBoard reports whether machine id holds an entry on ROM romID's board
// (record keeps one entry per address and the top maxScores).
func onBoard(romID, id string) bool {
	for _, s := range topScores(romID) {
		if s.Machine == id {
			return true
		}
	}
	return false
}

// better: higher score first, then fewer moves.
func better(a, b *Score) bool {
	return a.Value > b.Value || (a.Value == b.Value && a.Moves < b.Moves)
}

// ahead orders the stored board: outside players before the team's own keys,
// then better first, so the maxScores cap drops team rows before anyone else's.
func ahead(a, b *Score) bool {
	if ta, tb := IsTeam(a.Addr), IsTeam(b.Addr); ta != tb {
		return tb
	}
	return better(a, b)
}

// boardRows returns ROM romID's entries as shown: outside players first (best
// first), then the team's entries. Team status is read now, so a SetTeam
// after a finish moves that row.
func boardRows(romID string) (outside, teamRows []*Score) {
	for _, s := range topScores(romID) {
		if IsTeam(s.Addr) {
			teamRows = append(teamRows, s)
		} else {
			outside = append(outside, s)
		}
	}
	return outside, teamRows
}

func record(romID string, s *Score) {
	var list []*Score
	if v := scores.Get(key(romID)); v != nil {
		list = v.([]*Score)
	}
	for i, old := range list {
		if old.Addr == s.Addr {
			if !better(s, old) {
				return // best entry per address
			}
			list = append(list[:i:i], list[i+1:]...)
			break
		}
	}
	at := len(list)
	for i, e := range list {
		if ahead(s, e) {
			at = i
			break
		}
	}
	out := make([]*Score, 0, len(list)+1)
	out = append(out, list[:at]...)
	out = append(out, s)
	out = append(out, list[at:]...)
	if len(out) > maxScores {
		out = out[:maxScores]
	}
	scores.Set(key(romID), out)
}

func topScores(romID string) []*Score {
	if v := scores.Get(key(romID)); v != nil {
		return v.([]*Score)
	}
	return nil
}

// Scoreboard returns ROM romID's board as plain text, one line per entry:
// "rank address score moves machine", outside players best first; the team's
// own keys follow with "team" in place of a rank. "" while the ROM is
// unreviewed or hidden.
func Scoreboard(romID string) string {
	out := ""
	if !canonID(romID) {
		return out
	}
	v := roms.Get(key(romID))
	if v == nil || !boardVisible(v.(*Rom)) {
		return out // read-only: an unknown id is an empty board, not a panic
	}
	outside, teamRows := boardRows(romID)
	for i, s := range outside {
		out += strconv.Itoa(i+1) + " " + s.Addr.String() + " " + strconv.Itoa(s.Value) + " " + strconv.Itoa(s.Moves) + " " + s.Machine + "\n"
	}
	for _, s := range teamRows {
		out += "team " + s.Addr.String() + " " + strconv.Itoa(s.Value) + " " + strconv.Itoa(s.Moves) + " " + s.Machine + "\n"
	}
	return out
}
