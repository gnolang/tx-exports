// Package ecology (checked/ecology) holds the ecology's runs as claims that the chain checks
// on challenge (gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck) instead of running every
// generation itself. Two kinds of claim, in each of the two worlds (clean:
// ecoleague/v1; noisy: noisy/league):
//
//   - replay: one entry's 1,000 generations from the world of 1980, the 15
//     programs of 1980 and the entry in equal shares (the experiment
//     ecology/v2 and noisy/replay run on chain in full);
//   - population: the shared population, as a chain of claims: claim 0 is
//     the 15 programs of 1980 in equal shares for 1,000 generations; claim s
//     starts from claim s-1's final state (its parent), drops the members the
//     league has benched since, admits the league's next entry (in league
//     order, skipping benched ones) at 1% and runs 1,000 generations.
//
// Each generation is replicator.Step with the points per move of the
// league's stored matches, the payoffs ecology/v2 uses. The state of a run
// (the claim's states are bytes) is, for every program, its share, its peak
// share, the generation of the peak and the generation it fell below one in
// a million (or -1): 24 bytes per program.
//
// The realm computes every claim's start state itself; the poster claims
// the final state and the checkpoints (every 50 generations for a replay,
// every 25 for a population run), with a bond of at least 1 GNOT (testnet).
// For Window blocks anyone may challenge one interval: the chain re-runs
// those 50 (or 25) generations and strikes the claim if they do not end in
// its next checkpoint; the challenger gets the bond, and the population
// claims built on a struck one are void. The leagues still play every match
// on chain (the matches call the entrants' realms); only the replicator's
// arithmetic moved off chain. The older realms (ecology/v1, ecology/v2,
// noisy/ecology, noisy/replay) are not changed or read by this one.
package ecology

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck"
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	clean "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
	noisy "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

const (
	// Legends is the number of programs of 1980: league members 0 to 14.
	Legends = 15
	// Gens is the length of a replay and of each population run.
	Gens = 1000
	// ReplayEvery and PopEvery are the claims' checkpoint intervals, in generations.
	ReplayEvery = 50
	PopEvery    = 25
	// EntryShare is a newcomer's share of the population.
	EntryShare = replicator.One / 100
	// ExtinctBelow: a share below one in a million counts as extinct while it stays below.
	ExtinctBelow = replicator.One / 1000000
	// MinBond is the least bond of a claim, in ugnot (1 GNOT).
	MinBond = 1000000
	// Window is how many blocks a claim stays open to challenges.
	Window = 300
)

// meta is what this realm knows of a claim besides the book's record.
type meta struct {
	World   string // "clean" or "noisy"
	Kind    string // "replay" or "population"
	L       int    // the entry's league index (the admitted one for a population run; -1 for claim 0)
	Seq     int    // a population claim's place in its chain; -1 for a replay
	Members []int  // league index of every program of the run
	Dropped []int  // programs dropped at the start (benched by the league)
	Base    int    // the generation of the start state
	Next    int    // population: the first league index the next claim considers
}

var (
	book  = claimcheck.NewBook(MinBond, Window, ReplayEvery, 64)
	metas []*meta
	chains = map[string][]int{} // world -> population claim id at each seq (the latest posted)
)

func league(world string) (func() int, func(int) (string, string, int64), func(int) ([]int64, []int), func(string) int) {
	switch world {
	case "clean":
		return clean.Done, func(i int) (string, string, int64) { in := clean.Get(i); return in.ID, in.Name, in.Benched }, clean.Row, clean.Index
	case "noisy":
		return noisy.Done, func(i int) (string, string, int64) { in := noisy.Get(i); return in.ID, in.Name, in.Benched }, noisy.Row, noisy.Index
	}
	panic("checked: the world is clean or noisy")
}

// ---- the state of a run: 24 bytes per program

func encode(sh, pk []uint64, pg, bl []int) []byte {
	b := make([]byte, 0, 24*len(sh))
	for k := range sh {
		b = put64(b, sh[k])
		b = put64(b, pk[k])
		b = put32(b, uint32(pg[k]))
		b = put32(b, uint32(int32(bl[k])))
	}
	return b
}

func decode(b []byte) ([]uint64, []uint64, []int, []int) {
	if len(b) == 0 || len(b)%24 != 0 {
		panic("checked: a state is 24 bytes per program")
	}
	n := len(b) / 24
	sh, pk := make([]uint64, n), make([]uint64, n)
	pg, bl := make([]int, n), make([]int, n)
	for k := 0; k < n; k++ {
		r := b[24*k:]
		sh[k], pk[k] = get64(r), get64(r[8:])
		pg[k], bl[k] = int(get32(r[16:])), int(int32(get32(r[20:])))
	}
	return sh, pk, pg, bl
}

func put64(b []byte, v uint64) []byte {
	return append(b, byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32), byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

func put32(b []byte, v uint32) []byte { return append(b, byte(v>>24), byte(v>>16), byte(v>>8), byte(v)) }

func get64(b []byte) uint64 {
	return uint64(b[0])<<56 | uint64(b[1])<<48 | uint64(b[2])<<40 | uint64(b[3])<<32 | uint64(b[4])<<24 | uint64(b[5])<<16 | uint64(b[6])<<8 | uint64(b[7])
}

func get32(b []byte) uint32 { return uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3]) }

// ---- the machine: one replicator generation per step

type machine struct {
	pay  [][]uint64
	base int // the generation of step 0's state
}

// Step runs generation base+i+1.
func (m *machine) Step(i int, s []byte) []byte { return m.Run(i, 1, s) }

// Run runs n generations from step i.
func (m *machine) Run(i, n int, s []byte) []byte {
	sh, pk, pg, bl := decode(s)
	replicator.Check(sh, m.pay)
	for k := 0; k < n; k++ {
		replicator.Step(sh, m.pay)
		g := m.base + i + k + 1
		for j, x := range sh {
			if x > pk[j] {
				pk[j], pg[j] = x, g
			}
			if x < ExtinctBelow {
				if bl[j] < 0 {
					bl[j] = g
				}
			} else {
				bl[j] = -1
			}
		}
	}
	return encode(sh, pk, pg, bl)
}

// matrix is the points per move of every member against every other, from
// the league's stored matches (0 for a match not played).
func matrix(world string, members []int) [][]uint64 {
	_, _, row, _ := league(world)
	pay := make([][]uint64, len(members))
	for a, la := range members {
		pts, mv := row(la)
		pay[a] = make([]uint64, len(members))
		for b, lb := range members {
			if lb < len(mv) && mv[lb] > 0 {
				pay[a][b] = replicator.PerMove(pts[lb], int64(mv[lb]))
			}
		}
	}
	return pay
}

func machineOf(id int) *machine {
	m := metas[id]
	return &machine{pay: matrix(m.World, m.Members), base: m.Base}
}

// ---- start states

// fresh is n programs in equal shares at generation 0.
func fresh(n int) []byte {
	sh := replicator.Equal(n)
	pg, bl := make([]int, n), make([]int, n)
	for k := range bl {
		bl[k] = -1
	}
	return encode(sh, append([]uint64{}, sh...), pg, bl)
}

// replayOf returns the start state and the meta of entry's replay.
func replayOf(world, entry string) ([]byte, *meta) {
	done, get, _, index := league(world)
	l := index(entry)
	if l < Legends || l >= done() {
		panic("checked: " + entry + " is not an entry that has played all its league matches")
	}
	if _, _, benched := get(l); benched != 0 {
		panic("checked: " + entry + " was benched")
	}
	ms := make([]int, Legends+1)
	for k := 0; k < Legends; k++ {
		ms[k] = k
	}
	ms[Legends] = l
	return fresh(Legends + 1), &meta{World: world, Kind: "replay", L: l, Seq: -1, Members: ms, Base: 0}
}

// tip returns the next population seq of world and the claim it builds on (-1 for none).
func tip(world string) (int, int) {
	ids := chains[world]
	s := 0
	for s < len(ids) {
		if st := book.Status(ids[s], runtime.ChainHeight()); st == claimcheck.Struck || st == claimcheck.Void {
			break
		}
		s++
	}
	if s == 0 {
		return 0, -1
	}
	return s, ids[s-1]
}

// populationOf returns the start state and meta of world's next population claim.
func populationOf(world string) ([]byte, *meta, int) {
	done, get, _, _ := league(world)
	seq, parent := tip(world)
	if parent < 0 {
		if done() < Legends {
			panic("checked: the league has not played the matches of 1980 yet")
		}
		ms := make([]int, Legends)
		for k := range ms {
			ms[k] = k
		}
		return fresh(Legends), &meta{World: world, Kind: "population", L: -1, Seq: 0, Members: ms, Base: 0, Next: Legends}, -1
	}
	pm := metas[parent]
	l := pm.Next
	for ; l < done(); l++ {
		if _, _, benched := get(l); benched == 0 {
			break
		}
	}
	if l >= done() {
		panic("checked: no new entry has played all its league matches")
	}
	sh, pk, pg, bl := decode(book.Get(parent).Final)
	base := pm.Base + book.Get(parent).Steps
	var dropped []int
	for k, lk := range pm.Members {
		if _, _, benched := get(lk); benched != 0 && sh[k] != 0 && sh[k] < replicator.One {
			replicator.Drop(sh, k)
			if bl[k] < 0 {
				bl[k] = base
			}
			dropped = append(dropped, k)
		}
	}
	sh = replicator.Admit(sh, EntryShare)
	pk = append(pk, EntryShare)
	pg = append(pg, base)
	bl = append(bl, -1)
	ms := append(append([]int{}, pm.Members...), l)
	return encode(sh, pk, pg, bl), &meta{World: world, Kind: "population", L: l, Seq: seq, Members: ms, Dropped: dropped, Base: base, Next: l + 1}, parent
}

// ---- posting, checking, releasing

func bond(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("checked: post directly from a user account (gnokey maketx call -send)")
	}
	return unsafe.OriginSend().AmountOf("ugnot")
}

func record(cur realm, topic, note string, start []byte, m *meta, parent int, final, leaves string, steps, every int) int {
	f, err := hex.DecodeString(final)
	if err != nil {
		panic("checked: final is not hex")
	}
	id := book.Post(claimcheck.Post{
		Topic: topic, Note: note, Poster: cur.Previous().Address(), Bond: bond(cur), Height: runtime.ChainHeight(),
		Start: start, Final: f, Steps: steps, Every: every, Leaves: claimcheck.Hexes(leaves), Parent: parent,
	})
	metas = append(metas, m)
	chain.Emit("ClaimPosted", "id", strconv.Itoa(id), "topic", topic, "leaves", leaves)
	return id
}

// PostReplay posts a claim about entry's 1,000-generation replay in world
// (clean or noisy): its final state (hex) and its 21 checkpoint leaves
// (hex, comma-separated), with the coins sent as the bond. It returns the
// claim's id. The claim's topic is world/replay/<the entry's league index>.
func PostReplay(cur realm, world, entry, final, leaves, note string) int {
	start, m := replayOf(world, entry)
	return record(cur, world+"/replay/"+strconv.Itoa(m.L), note, start, m, -1, final, leaves, Gens, ReplayEvery)
}

// PostPopulation posts world's next population claim (see the package
// comment): its final state and its 41 checkpoint leaves.
func PostPopulation(cur realm, world, final, leaves, note string) int {
	start, m, parent := populationOf(world)
	id := record(cur, world+"/population/"+strconv.Itoa(m.Seq), note, start, m, parent, final, leaves, Gens, PopEvery)
	ids := chains[world]
	if m.Seq < len(ids) {
		ids[m.Seq] = id
	} else {
		ids = append(ids, id)
	}
	chains[world] = ids
	return id
}

// Check challenges interval c of claim id: state is the claim's checkpoint c
// (hex), proof its Merkle path, next the claim's leaf c+1 and nextProof its
// path (paths: hex, comma-separated, bottom first). The chain re-runs the
// interval's generations. It returns "agreed" (recorded), "struck" (the
// caller gets the bond, the claims built on it are void) or "late" (wrong,
// but the window had passed).
func Check(cur realm, id, c int, state, proof, next, nextProof string) string {
	s, err := hex.DecodeString(state)
	if err != nil {
		panic("checked: state is not hex")
	}
	nx := claimcheck.Hexes(next)
	if len(nx) != 1 {
		panic("checked: next is one leaf")
	}
	who := cur.Previous().Address()
	v := book.Check(id, c, s, claimcheck.Hexes(proof), nx[0], claimcheck.Hexes(nextProof), machineOf(id), runtime.ChainHeight(), who)
	switch {
	case v.Struck:
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), v.To, chain.NewCoins(chain.NewCoin("ugnot", v.Payout)))
		vs := ""
		for i, k := range v.Voided {
			if i > 0 {
				vs += ","
			}
			vs += strconv.Itoa(k)
		}
		chain.Emit("ClaimStruck", "id", strconv.Itoa(id), "interval", strconv.Itoa(c), "challenger", string(who), "voided", vs)
		return "struck"
	case v.Late:
		chain.Emit("ClaimChecked", "id", strconv.Itoa(id), "interval", strconv.Itoa(c), "result", "late")
		return "late"
	}
	chain.Emit("ClaimChecked", "id", strconv.Itoa(id), "interval", strconv.Itoa(c), "result", "agreed")
	return "agreed"
}

var released int // claims before this one are settled (released or struck)

// Release returns the bonds of up to max claims whose window has passed
// (oldest first) to their posters, and returns how many it paid. Anyone may
// call it.
func Release(cur realm, max int) int {
	h := runtime.ChainHeight()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	n := 0
	for released < book.Len() && n < max {
		cl := book.Get(released)
		if h < cl.Posted+Window {
			break
		}
		if cl.StruckAt == 0 && cl.Released == 0 {
			to, amt := book.Release(released, h)
			bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amt)))
			chain.Emit("BondReleased", "id", strconv.Itoa(released))
			n++
		}
		released++
	}
	return n
}

// ---- queries

// Prepare computes the claim a poster would make now: the replay of entry
// (kind "replay") or world's next population run (kind "population", entry
// ignored). It returns the final state and the leaves, as PostReplay and
// PostPopulation take them. It runs all 1,000 generations, so it is for
// tests and for nodes that allow that much query gas; our server computes
// the same off chain (tools/claims.mjs).
func Prepare(world, kind, entry string) (string, string, string) {
	var start []byte
	var m *meta
	every := ReplayEvery
	if kind == "replay" {
		start, m = replayOf(world, entry)
	} else {
		start, m, _ = populationOf(world)
		every = PopEvery
	}
	mc := &machine{pay: matrix(world, m.Members), base: m.Base}
	n := claimcheck.Points(Gens, every)
	s := start
	leaves, states := hex.EncodeToString(claimcheck.Leaf(0, s)), hex.EncodeToString(s)
	for c := 1; c < n; c++ {
		from, to := claimcheck.At(c-1, Gens, every), claimcheck.At(c, Gens, every)
		s = mc.Run(from, to-from, s)
		leaves += "," + hex.EncodeToString(claimcheck.Leaf(c, s))
		states += "," + hex.EncodeToString(s)
	}
	return hex.EncodeToString(s), leaves, states
}

// StartHex returns claim id's start state (what a challenger of interval 0 sends).
func StartHex(id int) string {
	m := metas[id]
	if m.Kind == "replay" {
		return hex.EncodeToString(fresh(Legends + 1))
	}
	if m.Seq == 0 {
		return hex.EncodeToString(fresh(Legends))
	}
	sh, pk, pg, bl := decode(book.Get(book.Get(id).Parent).Final)
	for _, k := range m.Dropped {
		replicator.Drop(sh, k)
		if bl[k] < 0 {
			bl[k] = m.Base
		}
	}
	sh = replicator.Admit(sh, EntryShare)
	return hex.EncodeToString(encode(sh, append(pk, EntryShare), append(pg, m.Base), append(bl, -1)))
}

// ClaimJSON returns claim id: the book's record and this realm's.
func ClaimJSON(id int) string {
	j := book.JSON(id, runtime.ChainHeight())
	m := metas[id]
	_, get, _, _ := league(m.World)
	eid, name := "", ""
	if m.L >= 0 {
		eid, name, _ = get(m.L)
	}
	s := ",\"world\":\"" + m.World + "\",\"kind\":\"" + m.Kind + "\",\"league\":" + strconv.Itoa(m.L) + ",\"entry\":" + strconv.Quote(eid) +
		",\"name\":" + strconv.Quote(name) + ",\"seq\":" + strconv.Itoa(m.Seq) + ",\"base\":" + strconv.Itoa(m.Base) +
		",\"members\":" + ints(m.Members) + ",\"dropped\":" + ints(m.Dropped) + "}"
	return j[:len(j)-1] + s
}

// ClaimsJSON returns up to n claims from id from, with the chain height and the rules.
func ClaimsJSON(from, n int) string {
	if from < 0 {
		from = 0
	}
	s := "{\"height\":" + strconv.FormatInt(runtime.ChainHeight(), 10) + ",\"len\":" + strconv.Itoa(book.Len()) +
		",\"window\":" + strconv.Itoa(Window) + ",\"minBond\":" + strconv.Itoa(MinBond) + ",\"released\":" + strconv.Itoa(released) + ",\"claims\":["
	for i := from; i < book.Len() && i < from+n; i++ {
		if i > from {
			s += ","
		}
		s += ClaimJSON(i)
	}
	return s + "]}"
}

func ints(xs []int) string {
	s := make([]string, len(xs))
	for i, x := range xs {
		s[i] = strconv.Itoa(x)
	}
	return "[" + strings.Join(s, ",") + "]"
}
