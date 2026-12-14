// Package arena is the dome where gnomes fight and breed.
//
// Every gnome is its own realm. The arena never deploys code itself (a realm
// cannot publish packages on Gno.land). Instead it works like a birth
// registry:
//
//  1. A breeder calls Breed with two parents and pays a stud fee to their
//     owners. The arena mixes the genes with the immutable genes package
//     and issues a birth ticket for one exact realm path under the breeder's
//     own address.
//  2. The breeder deploys the child realm at that path. The child's init
//     calls Claim, and the arena only accepts the claim from that exact path.
//
// The arena never trusts a child about its genes: the genome it stores is the
// one it computed, and every clash is decided here with that genome.
package thedome3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/combat"
	"gno.land/p/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/genes"
)

// Rules of the dome.
const (
	StartRating   = 1000
	MinRating     = 100
	BreedFee      = 100_000 // ugnot, split between the two parents' owners
	BreedCooldown = 20      // blocks a parent rests after breeding
	ClashCooldown = 3       // blocks a gnome rests after attacking
	MaxPending    = 3       // unclaimed birth tickets per breeder
	MaxFounders   = 8
	MaxPopulation = 400
	MaxClashLog   = 300
	MaxNameLen    = 18
	NoParent      = -1
)

// Gnome is one bot in the dome.
type Gnome struct {
	ID      int
	Name    string
	Genome  genes.Genome
	Gen     int
	ParentA int
	ParentB int
	FromA   [genes.NumGenes]bool
	Blended [genes.NumGenes]bool
	Mutated [genes.NumGenes]bool

	Owner address
	Path  string // the realm path this gnome lives at
	Alive bool   // true once its realm has been deployed and claimed

	Rating    int
	Wins      int
	Losses    int
	Draws     int
	Children  int
	Earned    int64 // ugnot earned as a parent
	TicketAt  int64
	BornAt    int64
	LastClash int64
	LastBreed int64
}

// ClashRecord is one fight. The rounds are not stored: anyone can replay
// them exactly with genes.Clash and the seed.
type ClashRecord struct {
	ID       int
	A, B     int
	Seed     string
	Winner   int // gnome ID, or NoParent for a draw
	DeltaA   int
	DeltaB   int
	Height   int64
	ViaRealm bool // started by the gnome's own realm rather than its owner
	// what each side had earned going in, so the fight replays exactly
	StatsA, StatsB combat.Stats
}

// State is kept in fixed pages of 32 entries. Adding a gnome or a fight only
// rewrites the one small page it lands in, so every write costs about the
// same gas on day one and on day ninety, however long the history gets.
const pageSize = 32

type gnomePage struct{ items [pageSize]*Gnome }
type clashPage struct{ items [pageSize]*ClashRecord }

var (
	admin      address
	selfPath   string
	gnomePages []*gnomePage
	nGnomes    int
	clashPages []*clashPage
	clashSeq   int // also the number of clashes stored
	founders   int
	pending    = map[string]int{} // breeder address -> unclaimed tickets
)

func gnomeAt(id int) *Gnome { return gnomePages[id/pageSize].items[id%pageSize] }

func pushGnome(g *Gnome) {
	if nGnomes%pageSize == 0 {
		gnomePages = append(gnomePages, &gnomePage{})
	}
	gnomePages[nGnomes/pageSize].items[nGnomes%pageSize] = g
	nGnomes++
}

// clashAt returns clash number id (ids start at 1).
func clashAt(id int) *ClashRecord { i := id - 1; return clashPages[i/pageSize].items[i%pageSize] }

func pushClash(c *ClashRecord) {
	i := c.ID - 1
	if i%pageSize == 0 {
		clashPages = append(clashPages, &clashPage{})
	}
	clashPages[i/pageSize].items[i%pageSize] = c
}

func pendingOf(addr address) int { return pending[addr.String()] }

func init() {
	admin = unsafe.OriginCaller()
	selfPath = unsafe.CurrentRealm().PkgPath()
}

// ---------------------------------------------------------------------------
// Founders

// Found issues a birth ticket for a founder (generation 0). Only the admin can
// do this, and only MaxFounders times. Pass an empty genome to roll one.
func Found(cur realm, name, genomeHex string) int {
	caller := cur.Previous()
	assert(caller.IsUserCall(), "call Found directly from a wallet")
	if admin == "" {
		// Only happens in tests: on chain, init records the deployer.
		admin = caller.Address()
	}
	assert(caller.Address() == admin, "only the admin can found gnomes")
	assert(founders < MaxFounders, "all founders are already placed")

	var g genes.Genome
	if genomeHex == "" {
		g = genes.Random(strconv.Itoa(founders) + ":" + strconv.FormatInt(runtime.ChainHeight(), 10))
	} else {
		parsed, err := genes.ParseHex(genomeHex)
		assert(err == nil, "bad genome")
		g = parsed
	}
	founders++

	gn := newTicket(cleanName(name), g, 0, NoParent, NoParent, caller.Address())
	return gn.ID
}

// ---------------------------------------------------------------------------
// Breeding

// Breed pays the stud fee and issues a birth ticket for a child of a and b.
// Send exactly BreedFee ugnot with the call. Returns the child's ID; deploy
// the child realm at ChildPath(id) to bring it to life.
func Breed(cur realm, a, b int, name string) int {
	caller := cur.Previous()
	assert(caller.IsUserCall(), "call Breed directly from a wallet")
	assert(unsafe.OriginSend().AmountOf("ugnot") == BreedFee, "send exactly "+strconv.Itoa(BreedFee)+" ugnot")
	assert(a != b, "a gnome cannot breed with itself")

	pa, pb := mustAlive(a), mustAlive(b)
	now := runtime.ChainHeight()
	for _, p := range []*Gnome{pa, pb} {
		assert(p.Wins > 0, p.Name+" has not won a clash yet")
		assert(p.LastBreed == 0 || now-p.LastBreed >= BreedCooldown, p.Name+" is resting after breeding")
	}
	breeder := caller.Address()
	assert(pendingOf(breeder) < MaxPending, "deploy your pending gnomes first")
	assert(nGnomes < MaxPopulation, "the dome is full")

	seed := strconv.FormatInt(now, 10) + ":" + strconv.Itoa(nGnomes) + ":" + breeder.String()
	birth := genes.Breed(pa.Genome, pb.Genome, seed)

	gen := pa.Gen
	if pb.Gen > gen {
		gen = pb.Gen
	}
	child := newTicket(cleanName(name), birth.Child, gen+1, a, b, breeder)
	child.FromA, child.Blended, child.Mutated = birth.FromA, birth.Blended, birth.Mutated

	pa.LastBreed, pb.LastBreed = now, now

	// Stud fee goes straight to the parents' owners.
	half := int64(BreedFee / 2)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), pa.Owner, chain.Coins{{"ugnot", half}})
	bk.SendCoins(cur.Address(), pb.Owner, chain.Coins{{"ugnot", int64(BreedFee) - half}})
	pa.Earned += half
	pb.Earned += int64(BreedFee) - half

	return child.ID
}

// Claim is called by a gnome realm from its init. The arena only accepts it
// from the exact path printed on the birth ticket.
func Claim(cur realm, id int) {
	g := mustGnome(id)
	from := cur.Previous().PkgPath()
	assert(from != "", "Claim must come from the gnome's realm")
	assert(from == g.Path, "this realm is not "+g.Path)
	assert(!g.Alive, "gnome already alive")

	g.Alive = true
	g.BornAt = runtime.ChainHeight()
	if n := pendingOf(g.Owner); n > 0 {
		pending[g.Owner.String()] = n - 1
	}
	if g.ParentA != NoParent {
		gnomeAt(g.ParentA).Children++
		gnomeAt(g.ParentB).Children++
	}
}

// ---------------------------------------------------------------------------
// Clashing

// Clash makes gnome a attack gnome b. The caller must own a.
func Clash(cur realm, a, b int) int {
	caller := cur.Previous()
	assert(caller.IsUserCall(), "call Clash directly from a wallet")
	assert(mustGnome(a).Owner == caller.Address(), "you do not own this gnome")
	return clash(a, b, false)
}

// ClashFrom lets a gnome's own realm start a fight on its own behalf.
func ClashFrom(cur realm, a, b int) int {
	assert(cur.Previous().PkgPath() == mustGnome(a).Path, "only gnome "+strconv.Itoa(a)+"'s realm can do this")
	return clash(a, b, true)
}

func clash(a, b int, viaRealm bool) int {
	assert(a != b, "a gnome cannot fight itself")
	ga, gb := mustAlive(a), mustAlive(b)
	now := runtime.ChainHeight()
	assert(ga.LastClash == 0 || now-ga.LastClash >= ClashCooldown, ga.Name+" is catching its breath")

	clashSeq++
	seed := strconv.FormatInt(now, 10) + ":" + strconv.Itoa(clashSeq)
	sa, sb := statsOf(ga), statsOf(gb)
	res := combat.Clash(ga.Genome, gb.Genome, sa, sb, seed)

	rec := &ClashRecord{ID: clashSeq, A: a, B: b, Seed: seed, Winner: NoParent, Height: now, ViaRealm: viaRealm, StatsA: sa, StatsB: sb}
	switch res.Winner {
	case 1:
		rec.Winner = a
		rec.DeltaA, rec.DeltaB = swing(ga.Rating, gb.Rating)
		ga.Wins++
		gb.Losses++
	case 2:
		rec.Winner = b
		rec.DeltaB, rec.DeltaA = swing(gb.Rating, ga.Rating)
		gb.Wins++
		ga.Losses++
	default:
		ga.Draws++
		gb.Draws++
	}
	ga.Rating = floor(ga.Rating + rec.DeltaA)
	gb.Rating = floor(gb.Rating + rec.DeltaB)
	ga.LastClash = now

	pushClash(rec)
	return rec.ID
}

// statsOf is what a gnome has built by fighting. Every clash trains it,
// win or lose. Children start from zero.
func statsOf(g *Gnome) combat.Stats { return combat.StatsFor(g.Wins+g.Losses+g.Draws, g.Wins) }

// swing is the rating change for a win: 16 points, more for an upset, fewer
// for beating a much weaker gnome.
func swing(winner, loser int) (int, int) {
	d := 16 + (loser-winner)/25
	if d < 4 {
		d = 4
	}
	if d > 32 {
		d = 32
	}
	return d, -d
}

// ---------------------------------------------------------------------------
// Reads

// ChildPath is where the realm for gnome id must be deployed.
func ChildPath(id int) string { return mustGnome(id).Path }

// OwnerOf returns the owner of gnome id.
func OwnerOf(id int) address { return mustGnome(id).Owner }

// Count is the number of gnomes, born or pending.
func Count() int { return nGnomes }

// Admin is the address that may place founders.
func Admin() address { return admin }

// ---------------------------------------------------------------------------
// internals

func newTicket(name string, g genes.Genome, gen, a, b int, owner address) *Gnome {
	id := nGnomes
	if name == "" {
		name = "gnome" + strconv.Itoa(id)
	}
	gn := &Gnome{
		ID: id, Name: name, Genome: g, Gen: gen, ParentA: a, ParentB: b,
		Owner: owner, Path: pathFor(owner, id), Rating: StartRating,
		TicketAt: runtime.ChainHeight(),
	}
	pushGnome(gn)
	pending[owner.String()]++
	return gn
}

func pathFor(owner address, id int) string {
	return runtime.ChainDomain() + "/r/" + owner.String() + "/spider" + strconv.Itoa(id)
}

func mustGnome(id int) *Gnome {
	assert(id >= 0 && id < nGnomes, "no gnome "+strconv.Itoa(id))
	return gnomeAt(id)
}

func mustAlive(id int) *Gnome {
	g := mustGnome(id)
	assert(g.Alive, g.Name+" has not hatched yet")
	return g
}

func cleanName(s string) string {
	s = strings.TrimSpace(s)
	out := make([]byte, 0, len(s))
	for i := 0; i < len(s) && len(out) < MaxNameLen; i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == ' ' {
			out = append(out, c)
		}
	}
	return string(out)
}

func floor(r int) int {
	if r < MinRating {
		return MinRating
	}
	return r
}

func assert(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}
