// Package wanderhat is the Hearth: every player gets a unique gnome that goes
// on crawls through real Gno.land apps. At each stop a small checker realm
// reads that app's own on-chain records and, if the player really used it,
// stamps the gnome with the app's item. A gnome hatches (rolls its look and
// rarity) at its first verified stop.
package wanderhat

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/gnomeart/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	maxFounders   = 10
	maxCrawlsJoin = 24
	recentSize    = 12
)

type gnome struct {
	Addr        string
	Joined      int64
	Hatched     bool
	Seed        string // hex sha256, set at hatch
	HatchStop   string
	HatchHeight int64
	Founder     bool
	Items       []string // item keys, in the order earned
	Stamps      []string // stop keys, in the order earned
	Crawls      []string // crawl ids joined
}

type claim struct {
	Height   int64
	Evidence string
}

var (
	selfPath string // gno.land/r/.../wanderhat/v0
	webPath  string // /r/.../wanderhat/v0 (for links)

	gnomes   = avl.NewTree() // addr -> *gnome
	joinSeq  = avl.NewTree() // zero-padded join number -> addr
	claims   = avl.NewTree() // addr + "/" + stop -> claim
	hatchMix string          // running entropy chain mixed into every hatch

	nGnomes, nHatched, nStamps, nFounders int
	tierCount                             [5]int

	recent []string // newest last
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	webPath = strings.TrimPrefix(selfPath, "gno.land")
	owner = unsafe.OriginCaller().String() // the deployer
	curators.Set(owner, true)
	hatchMix = selfPath
	seedStops()
}

// ---- joining --------------------------------------------------------------

// Join gives the signer an unhatched gnome. It hatches at the first stop.
func Join(cur realm) {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("join from your own wallet")
	}
	who := prev.Address().String()
	if gnomes.Has(who) {
		panic("you already have a gnome")
	}
	newGnome(who)
	note("A new gnome arrived: " + short(who))
}

func newGnome(who string) *gnome {
	g := &gnome{Addr: who, Joined: runtime.ChainHeight()}
	gnomes.Set(who, g)
	nGnomes++
	joinSeq.Set(pad(nGnomes), who)
	chain.Emit("GnomeJoined", "user", who)
	return g
}

// ---- stamping -------------------------------------------------------------

// Stamp is called by a registered checker realm (or an app that integrates
// directly) after it has verified that the signer really used the stop's
// app. The checker's package path must be the one registered for the stop;
// the player is always the transaction signer, never an argument.
func Stamp(cur realm, stopKey string, evidence string) {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		panic("only a registered checker realm can stamp")
	}
	st := getStop(stopKey)
	if st == nil || !st.Active {
		panic("unknown or inactive stop: " + stopKey)
	}
	if st.Checker != prev.PkgPath() {
		panic("realm " + prev.PkgPath() + " is not the checker for stop " + stopKey)
	}
	who := unsafe.OriginCaller().String()
	ck := who + "/" + stopKey
	if claims.Has(ck) {
		panic("this gnome already has the " + stopKey + " stamp")
	}
	if len(evidence) > 120 {
		evidence = evidence[:120]
	}
	g := getGnome(who)
	if g == nil {
		g = newGnome(who)
	}
	h := runtime.ChainHeight()
	claims.Set(ck, claim{Height: h, Evidence: cleanText(evidence, 120)})
	g.Stamps = append(g.Stamps, stopKey)
	if st.Item != "" {
		g.Items = append(g.Items, st.Item)
	}
	st.Claims++
	nStamps++
	chain.Emit("Stamped", "user", who, "stop", stopKey, "item", st.Item)

	if !g.Hatched {
		hatch(g, stopKey, h)
	}
	advanceCrawls(g)
	note(short(who) + " earned the " + gnomeart.ItemName(st.Item) + " at " + st.Name)
}

// hatch rolls the gnome's look. The seed mixes the player, the stop, the
// block height and a running chain of every earlier hatch, so nobody can
// pre-compute a Legendary with an empty wallet.
func hatch(g *gnome, stopKey string, h int64) {
	sum := sha256.Sum256([]byte(g.Addr + "|" + stopKey + "|" + strconv.FormatInt(h, 10) + "|" + hatchMix))
	g.Seed = hex.EncodeToString(sum[:])
	hatchMix = g.Seed
	g.Hatched = true
	g.HatchStop = stopKey
	g.HatchHeight = h
	if nFounders < maxFounders {
		g.Founder = true
		nFounders++
	}
	t := gnomeart.Roll(sum)
	tierCount[t.Tier]++
	nHatched++
	chain.Emit("Hatched", "user", g.Addr, "tier", gnomeart.TierName(t.Tier), "seed", g.Seed)
	if t.Tier >= gnomeart.TierEpic {
		note("A " + gnomeart.TierName(t.Tier) + " gnome hatched for " + short(g.Addr) + "!")
	}
}

func traitsOf(g *gnome) gnomeart.Traits {
	var seed [32]byte
	raw, err := hex.DecodeString(g.Seed)
	if err == nil && len(raw) == 32 {
		copy(seed[:], raw)
	}
	return gnomeart.Roll(seed)
}

// ---- helpers --------------------------------------------------------------

func getGnome(who string) *gnome {
	v := gnomes.Get(who)
	if v == nil {
		return nil
	}
	return v.(*gnome)
}

func note(s string) {
	recent = append(recent, s)
	if len(recent) > recentSize {
		recent = recent[len(recent)-recentSize:]
	}
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}

func short(addr string) string {
	if len(addr) < 12 {
		return addr
	}
	return addr[:6] + "…" + addr[len(addr)-4:]
}

// cleanText keeps a safe subset of characters for anything user-supplied
// that ends up in Render, so it cannot inject markdown or links.
func cleanText(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n >= max {
			break
		}
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '-' || r == '.' || r == ',' || r == '!' || r == '\'' || r == '=' || r == ':' || r == '&' || r == '?' || r == '@' || r == '_'
		if ok {
			b.WriteRune(r)
			n++
		}
	}
	return strings.TrimSpace(b.String())
}

func validKey(k string) bool {
	if len(k) == 0 || len(k) > 24 {
		return false
	}
	for _, r := range k {
		if !((r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-') {
			return false
		}
	}
	return true
}
