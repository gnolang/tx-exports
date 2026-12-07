package omen

// Omen — a seeded draw whose result is committed before any entry exists.
//
// A "random" draw on a public chain is a commitment problem, not a randomness
// problem. Three details decide whether the result can be trusted, and each has
// a test:
//
//   * the seed must be fixed before entries exist, or the organizer can pick a
//     seed that puts a friend first. Open() takes sha256 of the seed; the seed is
//     only accepted after the round closes, and the reveal is checked against the
//     commitment byte for byte.
//   * entries must not be accepted after the close, or the organizer can add a
//     ticket once the seed is known.
//   * the draw must be a permutation of the entries and must be reproducible:
//     the same (seed, entries) yields the same order, and every ticket appears
//     exactly once. A shuffle that can drop or duplicate a ticket is not a draw.
//
// The shuffle is a Fisher-Yates walk whose swaps come from sha256 of
// "omen/v1|<seed>|<i>|0" — no float, no clock, so anyone can recompute the order
// from the chain state and check that the winner is the one the contract reports.

import (
	"crypto/sha256"
	"strconv"

	"chain/runtime"
	"chain/runtime/unsafe"
)

// MaxEntries bounds a round so the order fits in one render.
const MaxEntries = 64

// Room is one draw. Texts and By are parallel; Order is filled by Draw.
type Room struct {
	Organizer string
	Label     string
	Commit    string
	Seed      string
	CloseAt   int64
	Texts     []string
	By        []string
	Order     []int
	Drawn     bool
}

var rooms []Room

func mustRoom(id int) {
	if id < 0 || id >= len(rooms) {
		panic("omen: no such round: " + strconv.Itoa(id))
	}
}

// Open starts a round. commit is hex sha256("omen/v1|<seed>") of a seed the
// organizer has already fixed; closeAt must be in the future.
func Open(cur realm, label, commit string, closeAt int64) int {
	if label == "" {
		panic("omen: empty label")
	}
	if len(commit) != 64 {
		panic("omen: commitment must be 64 hex characters")
	}
	if closeAt <= runtime.ChainHeight() {
		panic("omen: close height must be in the future")
	}
	rooms = append(rooms, Room{
		Organizer: unsafe.CurrentRealm().Address().String(),
		Label:     label,
		Commit:    commit,
		CloseAt:   closeAt,
	})
	return len(rooms) - 1
}

// Enter adds one ticket before the close. Duplicates are refused: two identical
// tickets would let one entry occupy two positions and call it two entries.
func Enter(cur realm, id int, text string) {
	mustRoom(id)
	if runtime.ChainHeight() >= rooms[id].CloseAt {
		panic("omen: entries are closed")
	}
	if text == "" {
		panic("omen: empty ticket")
	}
	if len(rooms[id].Texts) >= MaxEntries {
		panic("omen: round is full")
	}
	for i := 0; i < len(rooms[id].Texts); i++ {
		if rooms[id].Texts[i] == text {
			panic("omen: that ticket is already in the round")
		}
	}
	rooms[id].Texts = append(rooms[id].Texts, text)
	rooms[id].By = append(rooms[id].By, unsafe.CurrentRealm().Address().String())
}

// Reveal publishes the seed after the close. Only the organizer may reveal, and
// the seed must reproduce the commitment exactly.
func Reveal(cur realm, id int, seed string) {
	mustRoom(id)
	if unsafe.CurrentRealm().Address().String() != rooms[id].Organizer {
		panic("omen: only the organizer can reveal the seed")
	}
	if runtime.ChainHeight() < rooms[id].CloseAt {
		panic("omen: reveal before close")
	}
	if rooms[id].Drawn {
		panic("omen: round is already drawn")
	}
	if CommitOf(seed) != rooms[id].Commit {
		panic("omen: seed does not match the commitment")
	}
	rooms[id].Seed = seed
}

// Draw computes the order. It needs the close height and the revealed seed.
func Draw(cur realm, id int) {
	mustRoom(id)
	if runtime.ChainHeight() < rooms[id].CloseAt {
		panic("omen: draw before close")
	}
	if rooms[id].Seed == "" {
		panic("omen: seed not revealed")
	}
	if rooms[id].Drawn {
		panic("omen: round is already drawn")
	}
	rooms[id].Order = shuffle(rooms[id].Seed, len(rooms[id].Texts))
	rooms[id].Drawn = true
}

// CommitOf is the only accepted commitment encoding, exposed so the organizer can
// compute it from the same code path that checks it.
func CommitOf(seed string) string {
	b := sha256.Sum256([]byte("omen/v1|" + seed))
	return hexOf(b[:])
}

func hexOf(b []byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&15]
	}
	return string(out)
}

// rand64 is a sha256 block read as a big-endian uint64. Every draw step has its
// own block, so the sequence is reproducible without carrying PRNG state.
func rand64(seed string, i int) uint64 {
	b := sha256.Sum256([]byte("omen/v1|" + seed + "|" + strconv.Itoa(i) + "|0"))
	var x uint64
	for k := 0; k < 8; k++ {
		x = (x << 8) | uint64(b[k])
	}
	return x
}

// shuffle is Fisher-Yates from the top down. Writing it as an explicit loop (not
// a library call) is the point: the order can be recomputed in any language from
// the same three lines.
func shuffle(seed string, n int) []int {
	order := make([]int, n)
	for i := 0; i < n; i++ {
		order[i] = i
	}
	for i := n - 1; i > 0; i-- {
		j := int(rand64(seed, i) % uint64(i+1))
		order[i], order[j] = order[j], order[i]
	}
	return order
}

// ---- reads ----------------------------------------------------------------

func RoomCount() int { return len(rooms) }

func OrganizerOf(id int) string {
	if id < 0 || id >= len(rooms) {
		return ""
	}
	return rooms[id].Organizer
}

func LabelOf(id int) string {
	if id < 0 || id >= len(rooms) {
		return ""
	}
	return rooms[id].Label
}

func CommitOfRound(id int) string {
	if id < 0 || id >= len(rooms) {
		return ""
	}
	return rooms[id].Commit
}

func SeedOf(id int) string {
	if id < 0 || id >= len(rooms) {
		return ""
	}
	return rooms[id].Seed
}

func CloseAtOf(id int) int64 {
	if id < 0 || id >= len(rooms) {
		return 0
	}
	return rooms[id].CloseAt
}

func IsDrawn(id int) bool {
	if id < 0 || id >= len(rooms) {
		return false
	}
	return rooms[id].Drawn
}

func EntryCount(id int) int {
	if id < 0 || id >= len(rooms) {
		return 0
	}
	return len(rooms[id].Texts)
}

func EntryAt(id, j int) string {
	if id < 0 || id >= len(rooms) || j < 0 || j >= len(rooms[id].Texts) {
		return ""
	}
	return rooms[id].Texts[j]
}

func ByAt(id, j int) string {
	if id < 0 || id >= len(rooms) || j < 0 || j >= len(rooms[id].By) {
		return ""
	}
	return rooms[id].By[j]
}

// OrderAt is the entry index at position j of the drawn order.
func OrderAt(id, j int) int {
	if id < 0 || id >= len(rooms) || j < 0 || j >= len(rooms[id].Order) {
		return -1
	}
	return rooms[id].Order[j]
}

// WinnerOf is the ticket at position 0, or "" before the draw.
func WinnerOf(id int) string {
	if id < 0 || id >= len(rooms) || len(rooms[id].Order) == 0 {
		return ""
	}
	return rooms[id].Texts[rooms[id].Order[0]]
}

// ---- view -----------------------------------------------------------------

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func Render(path string) string {
	s := "# Omen\n\nA seeded draw: the organizer commits sha256 of a seed before any ticket\n"
	s += "exists, tickets close at a fixed height, and the order is a Fisher-Yates\n"
	s += "walk over sha256 blocks — reproducible from the chain state alone.\n\n"
	s += "* rounds: " + strconv.Itoa(len(rooms)) + "\n\n"
	if len(rooms) == 0 {
		s += "No rounds yet.\n"
		return s
	}
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(rooms) {
			s += "No round `" + path + "`.\n"
			return s
		}
		r := rooms[id]
		s += "## round " + strconv.Itoa(id) + " — " + r.Label + "\n\n"
		s += "* organizer: " + r.Organizer + "\n"
		s += "* closes at: " + strconv.FormatInt(r.CloseAt, 10) + "\n"
		s += "* commitment: " + r.Commit + "\n"
		if r.Seed == "" {
			s += "* seed: not revealed yet\n"
		} else {
			s += "* seed: " + r.Seed + "\n"
		}
		s += "* tickets: " + strconv.Itoa(len(r.Texts)) + "\n"
		if r.Drawn {
			s += "* winner: " + r.Texts[r.Order[0]] + "\n\n"
			s += "| position | ticket | entered by |\n| --- | --- | --- |\n"
			for j := 0; j < len(r.Order); j++ {
				k := r.Order[j]
				s += "| " + strconv.Itoa(j) + " | " + r.Texts[k] + " | " + short(r.By[k]) + " |\n"
			}
		} else {
			s += "\nNot drawn yet.\n"
		}
		return s
	}
	s += "| round | label | closes | tickets | drawn | winner |\n"
	s += "| --- | --- | --- | --- | --- | --- |\n"
	for id := 0; id < len(rooms); id++ {
		w := "—"
		if rooms[id].Drawn && len(rooms[id].Order) > 0 {
			w = rooms[id].Texts[rooms[id].Order[0]]
		}
		s += "| " + strconv.Itoa(id) + " | " + rooms[id].Label + " | " +
			strconv.FormatInt(rooms[id].CloseAt, 10) + " | " +
			strconv.Itoa(len(rooms[id].Texts)) + " | " +
			strconv.FormatBool(rooms[id].Drawn) + " | " + w + " |\n"
	}
	s += "\nA ticket that was never revealed as an entry cannot win: the order covers exactly\n"
	s += "the tickets that entered before the close.\n"
	return s
}
