// Package firstpint is an on-chain onboarding quest for gno.land.
//
// It takes a newcomer from zero to their first deployed realm in three
// quests, and proves each step on-chain:
//
//  1. Sign the tavern book  (your first transaction)
//  2. Tip the barkeep       (your first coin transfer)
//  3. Brew your own pint    (deploy your own realm whose init() checks in here)
//
// Quest 3 is verified on-chain: the graduation realm must live in the
// player's own address namespace (gno.land/r/<g1address>/...), which only
// that address can deploy to, and its init() must call Graduate. So a
// graduate has really deployed a realm from their own key.
//
// Other realms can read the results with IsGraduate and Progress, so
// "has deployed their first realm" becomes a credential any app can check.
package firstpint

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	maxNameLen  = 24
	maxToastLen = 140
	minTip      = int64(1) // any amount of ugnot counts
)

// Player is one newcomer's progress through the quests.
type Player struct {
	Addr      address
	Name      string
	Toast     string // message written in the tavern book
	SignedAt  int64  // block height of quest 1
	Tipped    int64  // total ugnot tipped (quest 2)
	TippedAt  int64
	Realm     string // pkgpath of the graduation realm (quest 3)
	Cheer     string // message the graduation realm sent
	GradAt    int64
	GradOrder int // 1 = first graduate ever
}

// QuestsDone returns how many of the three quests are complete.
func (p Player) QuestsDone() int {
	n := 0
	if p.SignedAt > 0 {
		n++
	}
	if p.Tipped > 0 {
		n++
	}
	if p.Realm != "" {
		n++
	}
	return n
}

var (
	players   avl.Tree // address string -> *Player
	book      avl.Tree // zero-padded signing order -> address string
	graduates avl.Tree // zero-padded graduation order -> address string
	tipJar    int64    // total ugnot tipped
	tippers   int
	selfPath  string // this realm's own pkgpath, captured at deploy time
)

func init(cur realm) {
	selfPath = cur.PkgPath()
}

// SignBook is quest 1: sign the tavern book with a name and a short toast.
// Call it once from your own key. Calling it again updates your name and toast.
func SignBook(cur realm, name, toast string) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("quest 1 must be signed by a person, from a key (gnokey or a wallet)")
	}
	name = cleanName(name)
	toast = strings.TrimSpace(toast)
	if len(toast) > maxToastLen {
		panic("toast is too long: keep it under " + strconv.Itoa(maxToastLen) + " characters")
	}

	addr := caller.Address()
	p := getPlayer(addr)
	if p == nil {
		p = &Player{Addr: addr, SignedAt: runtime.ChainHeight()}
		players.Set(addr.String(), p)
		book.Set(pad(book.Size()+1), addr.String())
	}
	p.Name = name
	p.Toast = toast
}

// Tip is quest 2: send any amount of ugnot with this call, for example
// `-send 1000ugnot`. Sign the book first.
func Tip(cur realm) {
	caller := cur.Previous()
	// IsUserCall, not IsUser: a maketx-run script could spend the coins it
	// was sent before calling Tip, and claim a tip it never left here.
	if !caller.IsUserCall() {
		panic("quest 2 must be a direct call from a key (gnokey maketx call or a wallet)")
	}
	p := getPlayer(caller.Address())
	if p == nil {
		panic("sign the tavern book first (quest 1: SignBook)")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount < minTip {
		panic("no tip received: add -send \"1000ugnot\" to your command")
	}
	if p.Tipped == 0 {
		tippers++
		p.TippedAt = runtime.ChainHeight()
	}
	p.Tipped += amount
	tipJar += amount
}

// Graduate is quest 3. It must be called by a realm, from that realm's
// init(), and that realm must live in the player's own address namespace:
// gno.land/r/<your g1 address>/<anything>. Only your key can deploy there,
// so this proves you deployed your first realm. Quests 1 and 2 come first.
func Graduate(cur realm, cheer string) {
	caller := cur.Previous()
	if caller.IsUser() {
		panic("quest 3 must be called by your own realm's init(), not from a key: see the template")
	}
	path := caller.PkgPath()
	owner, ok := ownerFromPath(path)
	if !ok {
		panic("your graduation realm must be deployed at gno.land/r/<your g1 address>/<name>, got " + path)
	}
	p := getPlayer(owner)
	if p == nil {
		panic("sign the tavern book first (quest 1) from " + owner.String())
	}
	if p.Tipped == 0 {
		panic("tip the barkeep first (quest 2) from " + owner.String())
	}
	if p.Realm != "" {
		return // already graduated; keep the first pint
	}
	cheer = strings.TrimSpace(cheer)
	if len(cheer) > maxToastLen {
		cheer = cheer[:maxToastLen]
	}
	p.Realm = path
	p.Cheer = cheer
	p.GradAt = runtime.ChainHeight()
	p.GradOrder = graduates.Size() + 1
	graduates.Set(pad(p.GradOrder), owner.String())
}

// IsGraduate reports whether addr has finished all three quests.
// Other realms can use it to gate features behind "has shipped a realm".
func IsGraduate(addr address) bool {
	p := getPlayer(addr)
	return p != nil && p.Realm != ""
}

// Progress returns a copy of a player's progress, and false if they never signed.
func Progress(addr address) (Player, bool) {
	p := getPlayer(addr)
	if p == nil {
		return Player{}, false
	}
	return *p, true
}

// Stats returns the number of signers, tippers, graduates and the tip jar in ugnot.
func Stats() (signers, tipCount, grads int, jar int64) {
	return book.Size(), tippers, graduates.Size(), tipJar
}

func getPlayer(addr address) *Player {
	v := players.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

// ownerFromPath returns the address that owns a pkgpath of the form
// gno.land/r/<g1address>/<name>[/...].
func ownerFromPath(path string) (address, bool) {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) {
		return "", false
	}
	parts := strings.Split(path[len(prefix):], "/")
	if len(parts) < 2 || parts[1] == "" {
		return "", false
	}
	addr := address(parts[0])
	if !addr.IsValid() {
		return "", false
	}
	return addr, true
}

func cleanName(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		panic("pick a name for the tavern book")
	}
	if len(name) > maxNameLen {
		panic("name is too long: keep it under " + strconv.Itoa(maxNameLen) + " characters")
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '-' || r == '_' || r == '.'
		if !ok {
			panic("names can use letters, numbers, spaces, - _ and . only")
		}
	}
	return name
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

// safe renders user text as inline markdown that can't inject links or HTML.
func safe(s string) string {
	return sanitize.InlineText(s)
}

func avlTree() avl.Tree {
	return avl.Tree{}
}
