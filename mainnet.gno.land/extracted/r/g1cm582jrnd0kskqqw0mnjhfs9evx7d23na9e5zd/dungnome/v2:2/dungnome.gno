// Package dungnome is an on-chain dungeon that teaches you to build on Gno.
//
// The tower has three acts:
//
//   - Act I, The Workshop: quiz floors about the builder's tools. Each one
//     ends with an on-chain proof that only you can give (your first
//     transaction, a word only your gnoweb page shows, ...).
//   - Act II, The Inner Halls, and Act III, The Deep: coding floors. You
//     deploy a realm under your own address that implements the floor's
//     interface, then call Submit from it. A floor pack realm tests your code
//     on-chain with inputs you cannot predict.
//
// Coding floors live in separate floor pack realms under
// gno.land/r/<ns>/dungnome/floors/<id>, which register themselves with
// RegisterFloor. New floors can be added without touching this realm or
// anyone's progress.
//
// A bonus room teaches building with an AI agent over MCP: the agent binds
// itself to you with BindFamiliar and you accept it with AcceptFamiliar.
package dungnome

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const (
	quizXP       = 50  // reward for each Act I floor
	firstBloodXP = 50  // bonus for the first hero to clear a coding floor
	familiarXP   = 100 // bonus for accepting a familiar the first time
)

// Hero is one player's progress.
type Hero struct {
	Addr        string
	XP          int
	EnteredAt   int64  // block height of the hero's Enter transaction
	FirstBloods int    // coding floors this hero cleared first
	Familiar    string // address of the accepted AI agent, "" if none
	cleared     *avl.Tree // floorID → int64 (block height of the clear)
}

func (h *Hero) hasCleared(floorID string) bool { return h.cleared.Has(floorID) }

var (
	admin       *ownable.Ownable // deployer; may only pause the dungeon
	paused      bool
	heroes      = avl.NewTree() // address string → *Hero
	bindings    = avl.NewTree() // agent address → hero address it bound to
	totalClears int
	realmPath   string // e.g. "gno.land/r/<ns>/dungnome/v2"
	packPrefix  string // e.g. "gno.land/r/<ns>/dungnome/floors/"
)

func init() {
	// During init, the origin caller is the account deploying this realm.
	admin = ownable.NewWithAddress(unsafe.OriginCaller())
	realmPath = unsafe.CurrentRealm().PkgPath()
	packPrefix = realmPath[:strings.LastIndex(realmPath, "/")] + "/floors/"
	initSalt(unsafe.OriginCaller())
	initQuizFloors()
}

// ---------------- Act I: quiz floors ----------------

// Enter is your first transaction: call it directly from your wallet. It
// creates your hero and clears floor O1.
func Enter(cur realm) string {
	assertOpen()
	who := walletCaller(cur, "Enter")
	h := heroOrNil(who)
	if h == nil {
		h = &Hero{Addr: who, EnteredAt: runtime.ChainHeight(), cleared: avl.NewTree()}
		heroes.Set(who, h)
	}
	if !h.hasCleared("o1") {
		award(h, mustFloor("o1"))
	}
	return "welcome to the tower, " + who
}

// Answer submits the on-chain proof for a quiz floor. Call it directly from
// your wallet; the answer is different for every hero.
func Answer(cur realm, floorID, answer string) string {
	assertOpen()
	who := walletCaller(cur, "Answer")
	h := mustHero(who)
	f := mustFloor(floorID)
	if !f.quiz {
		panic(floorID + " is a coding floor: deploy a realm and call Submit from it")
	}
	if h.hasCleared(f.info.ID) {
		return "already cleared"
	}
	assertUnlocked(h, f)
	if want := quizAnswer(f.info.ID, h); strings.TrimSpace(answer) != want {
		panic("wrong answer")
	}
	award(h, f)
	return "cleared " + f.info.ID
}

// ---------------- Acts II and III: coding floors ----------------

// Submit tests your solution for a coding floor. Call it from your own realm,
// deployed under gno.land/r/<your-address>/..., in a transaction you sign:
//
//	func Submit(cur realm) string {
//		return dungnome.Submit(cross(cur), "f1", greeter{})
//	}
func Submit(cur realm, floorID string, solution any) string {
	assertOpen()

	// Identity comes from the calling realm's namespace, never from an
	// argument, and the namespace owner must be the signer.
	caller := cur.Previous()
	if !caller.IsCode() {
		panic("submit from your own deployed realm")
	}
	owner := ownerFromPkgPath(caller.PkgPath())
	if owner == "" {
		panic("your realm must live in your address namespace: gno.land/r/<your-address>/...")
	}
	if signer := unsafe.OriginCaller().String(); owner != signer {
		panic("namespace owner (" + owner + ") must be the signer (" + signer + ")")
	}

	h := mustHero(owner)
	f := mustFloor(floorID)
	if f.quiz {
		panic(floorID + " is a quiz floor: answer it with Answer from your wallet")
	}
	if h.hasCleared(f.info.ID) {
		return "already cleared"
	}
	assertUnlocked(h, f)

	// Checks first; the pack runs the player's code. Any panic reverts the
	// whole transaction, so no state changes before this point.
	if msg := f.trial.Run(cross(cur), owner, solution); msg != "" {
		panic("trial failed: " + msg)
	}
	// The trial ran the player's code, which may have called Submit again
	// (re-entrancy). Check again so a floor is never awarded twice.
	if h.hasCleared(f.info.ID) {
		return "already cleared"
	}
	award(h, f)
	return "cleared " + f.info.ID
}

// ---------------- Bonus room: familiars (AI agents over MCP) ----------------

// BindFamiliar is called by an AI agent, from the agent's own key, to offer
// itself as the familiar of hero.
func BindFamiliar(cur realm, hero address) string {
	assertOpen()
	agent := walletCaller(cur, "BindFamiliar")
	if !hero.IsValid() {
		panic("invalid hero address")
	}
	if agent == hero.String() {
		panic("an agent cannot be its own hero: use a separate key for the agent")
	}
	bindings.Set(agent, hero.String())
	chain.Emit("FamiliarBound", "agent", agent, "hero", hero.String())
	return "bound to " + hero.String() + "; now the hero must call AcceptFamiliar"
}

// AcceptFamiliar is called by the hero to accept an agent that already bound
// itself with BindFamiliar. Two different keys sign, so the link is proven.
func AcceptFamiliar(cur realm, agent address) string {
	assertOpen()
	who := walletCaller(cur, "AcceptFamiliar")
	h := mustHero(who)
	v := bindings.Get(agent.String())
	if v == nil || v.(string) != who {
		panic("that agent has not bound itself to you: run BindFamiliar from the agent first")
	}
	if h.Familiar == "" {
		h.XP += familiarXP
	}
	h.Familiar = agent.String()
	chain.Emit("FamiliarAccepted", "hero", who, "agent", h.Familiar)
	return "familiar accepted"
}

// ---------------- Shared helpers ----------------

// award records a clear. It is only reached after every check passed.
func award(h *Hero, f *floor) {
	height := runtime.ChainHeight()
	gained := f.info.XP
	if !f.quiz && f.FirstBlood == "" {
		f.FirstBlood = h.Addr
		gained += firstBloodXP
		h.FirstBloods++
	}
	h.XP += gained
	h.cleared.Set(f.info.ID, height)
	f.Clears++
	f.pushRecent(h.Addr)
	totalClears++
	chain.Emit("FloorCleared", "hero", h.Addr, "floor", f.info.ID, "xp", strconv.Itoa(gained))
}

// walletCaller returns the signer of a direct wallet call (MsgCall), and
// panics for calls coming through a realm or a MsgRun script.
func walletCaller(cur realm, fn string) string {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("call " + fn + " directly from your wallet")
	}
	return p.Address().String()
}

func assertOpen() {
	if paused {
		panic("the dungeon is closed for maintenance")
	}
}

// assertUnlocked: a floor needs the floor named by requiredFloor.
func assertUnlocked(h *Hero, f *floor) {
	if req := requiredFloor(f); req != nil && !h.hasCleared(req.info.ID) {
		panic("floor locked: clear " + strings.ToUpper(req.info.ID) + " first")
	}
}

func mustHero(addr string) *Hero {
	h := heroOrNil(addr)
	if h == nil {
		panic("enter the dungeon first: call Enter from your wallet")
	}
	return h
}

func heroOrNil(addr string) *Hero {
	v := heroes.Get(addr)
	if v == nil {
		return nil
	}
	return v.(*Hero)
}

// ownerFromPkgPath: "gno.land/r/g1abc.../f1" → "g1abc...". Returns "" when the
// path is not a realm in a valid address namespace.
func ownerFromPkgPath(pkgPath string) string {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(pkgPath, prefix) {
		return ""
	}
	rest := pkgPath[len(prefix):]
	i := strings.Index(rest, "/")
	if i <= 0 || !address(rest[:i]).IsValid() {
		return "" // registered names (r/alice/...) are not supported yet
	}
	return rest[:i]
}

// ---------------- Read API for other realms ----------------

// Cleared reports whether addr cleared floorID.
func Cleared(addr address, floorID string) bool {
	h := heroOrNil(addr.String())
	return h != nil && h.hasCleared(floorID)
}

// XP returns the total XP of addr (0 if it never played).
func XP(addr address) int {
	if h := heroOrNil(addr.String()); h != nil {
		return h.XP
	}
	return 0
}

// Level returns the level of addr (1 if it never played).
func Level(addr address) int { return levelFor(XP(addr)) }

// FamiliarOf returns the AI agent accepted by addr, or "".
func FamiliarOf(addr address) string {
	if h := heroOrNil(addr.String()); h != nil {
		return h.Familiar
	}
	return ""
}

// levelThresholds[i] is the minimum XP for level i+1.
// Act I is worth about 200 XP, Act II about 650, Act III about 750: level 7
// means the whole tower is cleared.
var levelThresholds = []int{0, 150, 400, 700, 1000, 1300, 1600}

func levelFor(xp int) int {
	lvl := 0
	for _, threshold := range levelThresholds {
		if xp >= threshold {
			lvl++
		}
	}
	return lvl
}

// ---------------- Admin ----------------

// SetPaused stops or reopens the dungeon. Hero progress is never touched.
func SetPaused(cur realm, p bool) {
	admin.AssertOwnedBy(cur.Previous().Address())
	paused = p
}

func IsPaused() bool   { return paused }
func Admin() address   { return admin.Owner() }
func TotalClears() int { return totalClears }
func HeroCount() int   { return heroes.Size() }
func RealmPath() string { return realmPath }
