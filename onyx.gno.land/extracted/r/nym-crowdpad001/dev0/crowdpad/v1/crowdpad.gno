// Package crowdpad is a CHIP-8 computer that lives inside a Gno realm.
//
// The interpreter is the pure package p/.../chip8. This realm keeps a ROM
// registry and a set of machines. Every machine is a plain chip8.Machine
// value persisted in the realm's state, so a keypress is a transaction:
// validators run a batch of CHIP-8 cycles and the framebuffer moves forward.
// Render draws the screen, the registers and a keypad of transaction links.
//
// No server of ours: gnoweb renders Render(path); wallets sign the calls.
//
// Crossing functions (every panic message starts with "crowdpad: "):
//
//	Upload(name, author, licence, profile, keyMap, romHex) string  anyone, <= 10 per address
//	Hide(romID, hidden)                                             admin
//	Relabel(romID, name, author, licence, profile, keyMap)          admin: correct a ROM's metadata
//	New(romID) string                                               anyone, <= 4 machines per address
//	Press(id, key, cycles)                                          owner
//	Run(id, cycles)                                                 owner
//	Reset(id, romID)                                                owner
//	Fork(id, into) string                                           anyone
//	SetShared(romID) string                                         admin: create or re-point the shared arcade
//	SetCooldown(blocks)                                             admin: per-address wait between shared presses
//	SetExhibit(id)                                                  admin: the machine the home page opens on
//	SetTeam(addr, on)                                               admin: label an address's board entries "(team)"
//
// The shared arcade is one machine anyone can Press (cooldown per address,
// at most DefaultCycles per press, no Run); its Reset opens once it is
// Halted or Trapped. A ROM finishes by jumping to itself with V0 = 1; the
// finishing tx records score V1 on the ROM's board (rom/<id>).
package crowdpad

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/nt/avl/v0"

	chip8 "gno.land/p/nym-crowdpad001/dev0/chip8/v0"
)

// Rom is one registered program. Bytes load at 0x200.
type Rom struct {
	ID       string
	Name     string
	Author   string
	Licence  string
	Profile  string // quirk profile: "vip" or "octo"
	KeyMap   string // optional role hints, e.g. "2:^ 4:< 6:> 8:v"
	Bytes    []byte
	Hash     string // hex SHA-256 of Bytes; one registration per program
	Uploader address
	Height   int64
	Reviewed bool // listed in the gallery with a thumbnail
	Hidden   bool // delisted by the admin; existing machines keep running
	Plays    int  // machines created from it with New
}

// Box is one machine and what the realm knows about its history.
type Box struct {
	ID         string
	Owner      address
	RomID      string
	Snap       []byte       // the machine, as chip8.Snapshot bytes (compact in storage)
	Prev       []byte       // framebuffer at the start of the last Press/Run tx (afterglow), 256 bytes; nil = blank
	Created    int64        // block height of New / Fork
	LastTx     int64        // block height of the last tx that touched the machine
	LastBy     address      // who sent it
	LastUsed   int64        // cycles that tx ran
	LastStatus chip8.Status // what the last Step reported (WaitingKey, OutOfFuel, ...)
	Moves      int          // Press + Run txs across the fork lineage
	Forks      int          // times this machine was forked
	ForkedFrom string       // source machine id, "" for New
	Scored     bool         // this machine's one score record is written (A24)
}

// Score is one finished run on a ROM's board.
type Score struct {
	Addr    address // who sent the finishing tx
	Value   int     // V1 when the ROM jumped to itself with V0 = 1 (higher is better)
	Moves   int     // Press + Run txs across the fork lineage (fewer breaks ties)
	Machine string  // the machine that finished
	Height  int64
}

var (
	admin address

	roms      avl.Tree // rom id -> *Rom (every ROM)
	listed    avl.Tree // rom id -> *Rom: reviewed and not hidden (gallery, New buttons)
	pending   avl.Tree // rom id -> *Rom: unreviewed and not hidden (text-only list)
	romByHash avl.Tree // hex SHA-256 -> rom id
	uploadsBy avl.Tree // address -> int
	machines  avl.Tree // machine id -> *Box
	byOwner   avl.Tree // address -> []string machine ids

	nextRom     uint64
	nextMachine uint64

	scores     avl.Tree // rom id -> []*Score, best first, one per address, top maxScores
	team       avl.Tree // address -> true: the team's own keys besides the admin (SetTeam)
	lastShared avl.Tree // address -> height of its last Press on the shared machine

	shared   string // id of the shared arcade machine, "" = none (SetShared)
	exhibit  string // id of the exhibit machine the home page opens on, "" = none (SetExhibit)
	cooldown int64  = defaultCooldown // blocks between one address's presses on the shared machine

	recent []string // the last wallCandidates machines touched on a listed ROM, most recent first (positions wall, A23)
	self   string // this realm's package path, from init (links and printed commands)
)

// deployer is the registry admin, fixed at compile time: the realm is
// immutable once deployed, so the admin must not depend on who or what
// enables the package (on Onyx an oracle enables inert packages). A fork of
// this repo sets its own key here. scripts/deploy.sh checks Admin() against
// it after every deploy.
const deployer address = "g187uq7s9g4npp5v8kx0x2dtzzw8c0ay0jjmj0eg"

// init runs when the package is enabled. No seeding here: ROMs go up with
// Upload calls.
func init(cur realm) {
	self = cur.PkgPath()
	admin = deployer
}

// --- read-only API (vm/qeval and importers) ---

// Admin returns the registry admin.
func Admin() address { return admin }

// DefaultCycles is the batch size the keypad links send per press.
func DefaultCycles() int { return defaultCycles }

// MaxCycles is the largest batch one Press or Run accepts.
func MaxCycles() int { return maxCycles }

// FrameHash returns the hex SHA-256 of machine id's framebuffer.
func FrameHash(id string) string {
	return mustBox(id).machine().FrameHash()
}

// RomByHash returns the id of the ROM whose bytes hash to h (hex SHA-256), or "".
func RomByHash(h string) string {
	v := romByHash.Get(h)
	ok := v != nil
	if !ok {
		return ""
	}
	return v.(string)
}

// RomInfo returns a ROM's public metadata.
func RomInfo(id string) (name, licence, profile string, size int) {
	r := mustRom(id)
	return r.Name, r.Licence, r.Profile, len(r.Bytes)
}

// MachinesOf returns the ids of addr's machines.
func MachinesOf(addr address) []string {
	return ownerIDs(addr) // read-only for callers: the GnoVM refuses a write into it from another realm (z_ids)
}

// --- helpers ---

func caller(cur realm) address {
	return cur.Previous().Address()
}

func mustRom(id string) *Rom {
	var v any
	if canonID(id) {
		v = roms.Get(key(id))
	}
	ok := v != nil
	if !ok {
		panic("crowdpad: no ROM with id " + strconv.Quote(clip(id, 20)))
	}
	return v.(*Rom)
}

func mustBox(id string) *Box {
	v := findBox(id)
	ok := v != nil
	if !ok {
		panic("crowdpad: no machine with id " + strconv.Quote(clip(id, 20)))
	}
	return v.(*Box)
}

// findBox returns machine id, or nil. Only the canonical spelling of an id
// finds it ("7", never "07" or "000000000007"), so two strings never name
// one machine.
func findBox(id string) any {
	if !canonID(id) {
		return nil
	}
	return machines.Get(key(id))
}

// canonID reports whether id is a canonical machine or ROM id: 1-12
// decimal digits with no leading zero.
func canonID(id string) bool {
	if len(id) == 0 || len(id) > 12 || id[0] == '0' {
		return false
	}
	for i := 0; i < len(id); i++ {
		if id[i] < '0' || id[i] > '9' {
			return false
		}
	}
	return true
}

func mustOwn(b *Box, who address) {
	if isShared(b) {
		panic("crowdpad: machine " + b.ID + " is the shared arcade: anyone can press it, nobody owns it; fork it to play your own copy")
	}
	if b.Owner != who {
		panic("crowdpad: machine " + b.ID + " belongs to " + b.Owner.String() + "; fork it to play your own copy")
	}
}

// withID returns a new slice: ids (as stored in byOwner) plus id. It never
// appends into the array the tree still holds.
func withID(ids []string, id string) []string {
	out := make([]string, len(ids), len(ids)+1)
	copy(out, ids)
	return append(out, id)
}

func ownerIDs(addr address) []string {
	v := byOwner.Get(addr.String())
	ok := v != nil
	if !ok {
		return nil
	}
	return v.([]string)
}

func romHash(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func clip(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}

// markLatest records that machine b was just touched: move-to-front, one
// entry per machine, at most wallCandidates entries. Only machines whose ROM
// is reviewed and not hidden enter, so unreviewed uploads cannot push the
// wall's machines out; the extra candidates cover a later Hide.
func markLatest(b *Box) {
	if r := romOf(b); r == nil || !r.Reviewed || r.Hidden {
		return
	}
	id := b.ID
	out := make([]string, 0, wallCandidates)
	out = append(out, id)
	for _, r := range recent {
		if r != id && len(out) < wallCandidates {
			out = append(out, r)
		}
	}
	recent = out
}

func height() int64 { return runtime.ChainHeight() }

// key is the tree key of a canonical decimal id (see canonID): zero-padded
// so the trees iterate in numeric order ("2" before "10").
func key(id string) string {
	if len(id) >= 12 {
		return id
	}
	return "000000000000"[len(id):] + id
}

// machine restores the box's machine from its snapshot.
func (b *Box) machine() *chip8.Machine {
	m := new(chip8.Machine)
	if err := m.Restore(b.Snap); err != nil {
		panic("crowdpad: machine " + b.ID + ": " + err.Error())
	}
	return m
}

// save stores m back into the box.
func (b *Box) save(m *chip8.Machine) { b.Snap = m.Snapshot() }

// packFB packs a framebuffer into 256 big-endian bytes.
func packFB(fb [chip8.Height]uint64) []byte {
	out := make([]byte, 0, chip8.Height*8)
	for _, row := range fb {
		out = append(out, byte(row>>56), byte(row>>48), byte(row>>40), byte(row>>32),
			byte(row>>24), byte(row>>16), byte(row>>8), byte(row))
	}
	return out
}

// prevFB unpacks Prev; a missing Prev is a blank screen.
func (b *Box) prevFB() [chip8.Height]uint64 {
	var fb [chip8.Height]uint64
	if len(b.Prev) != chip8.Height*8 {
		return fb
	}
	for r := 0; r < chip8.Height; r++ {
		var row uint64
		for i := 0; i < 8; i++ {
			row = row<<8 | uint64(b.Prev[r*8+i])
		}
		fb[r] = row
	}
	return fb
}
