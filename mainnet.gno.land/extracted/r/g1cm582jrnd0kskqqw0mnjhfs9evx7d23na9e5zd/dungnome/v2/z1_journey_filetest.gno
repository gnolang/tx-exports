// PKGPATH: gno.land/r/g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/quest
// A player clears O1, then takes the skip path into Act II, clears F1-F7 and
// both guided projects against the real floor packs, and claims the Act II
// and Act III certificates. Each solution is what a player would deploy.
package quest

import (
	"chain"
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/certs"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f1"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f2"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f3"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f4"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f5"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f6"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f7"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p2"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p3"
)

const hero = "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"

// F1
type greeter struct{}

func (greeter) Greet(n string) string { return "Hello, " + n + "!" }

// F2
type shrine struct{}

func (shrine) Page(title string, items []string) string {
	out := "# " + title + "\n"
	for _, it := range items {
		out += "- " + it + "\n"
	}
	return out
}

// F3
type vault struct{ t *avl.Tree }

func (v *vault) Set(k string, x int) { v.t.Set(k, x) }
func (v *vault) Size() int           { return v.t.Size() }
func (v *vault) Get(k string) (int, bool) {
	x := v.t.Get(k)
	if x == nil {
		return 0, false
	}
	return x.(int), true
}
func (v *vault) Keys(offset, limit int) []string {
	var out []string
	v.t.IterateByOffset(offset, limit, func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// F4
type herald struct{}

func (herald) Announce(m string) string { return dungnome.Seal(m) }

// F5
type bank struct{ bal *avl.Tree }

func (b *bank) get(who string) int {
	x := b.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}
func (b *bank) BalanceOf(who address) int { return b.get(who.String()) }
func (b *bank) Deposit(cur realm, amount int) {
	who := cur.Previous().Address().String()
	b.bal.Set(who, b.get(who)+amount)
}
func (b *bank) Withdraw(cur realm, amount int) error {
	who := cur.Previous().Address().String()
	if b.get(who) < amount {
		return errors.New("insufficient balance")
	}
	b.bal.Set(who, b.get(who)-amount)
	return nil
}

// F7
type keeper struct {
	owner address
	motto string
}

func (k *keeper) Motto() string { return k.motto }
func (k *keeper) SetMotto(cur realm, motto string) error {
	if cur.Previous().Address() != k.owner {
		return errors.New("only the owner may change the motto")
	}
	k.motto = motto
	return nil
}

// P2
type book struct{ entries *avl.Tree }

func (b *book) Count() int { return b.entries.Size() }
func (b *book) Sign(cur realm, msg string) error {
	if strings.TrimSpace(msg) == "" || len(msg) > 140 {
		return errors.New("bad message")
	}
	b.entries.Set(cur.Previous().Address().String(), msg)
	return nil
}
func (b *book) Page(path string) string {
	out := "# Guestbook\n\n"
	b.entries.Iterate("", "", func(k string, v any) bool {
		out += "- " + k + ": " + v.(string) + "\n"
		return false
	})
	return out
}

// P3
type treasury struct {
	owner  address
	paused bool
	bal    *avl.Tree
}

func (t *treasury) get(who string) int {
	x := t.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}
func (t *treasury) BalanceOf(who address) int { return t.get(who.String()) }
func (t *treasury) Deposit(cur realm, amount int) error {
	if t.paused || amount <= 0 {
		return errors.New("refused")
	}
	who := cur.Previous().Address().String()
	t.bal.Set(who, t.get(who)+amount)
	return nil
}
func (t *treasury) Withdraw(cur realm, amount int) error {
	who := cur.Previous().Address().String()
	if t.paused || amount <= 0 || amount > t.get(who) {
		return errors.New("refused")
	}
	t.bal.Set(who, t.get(who)-amount)
	return nil
}
func (t *treasury) SetPaused(cur realm, paused bool) error {
	if cur.Previous().Address() != t.owner {
		return errors.New("only the owner")
	}
	t.paused = paused
	return nil
}

const floors = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/"

func main(cur realm) {
	// O1: enter from the wallet.
	testing.SetRealm(testing.NewUserRealm(address(hero)))
	println(dungnome.Enter(cross(cur)))

	// Back in the player's realm for the coding floors.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + hero + "/quest"))
	println(dungnome.Submit(cross(cur), "f1", greeter{}))
	println(dungnome.Submit(cross(cur), "f2", shrine{}))
	println(dungnome.Submit(cross(cur), "f3", &vault{t: avl.NewTree()}))
	println(dungnome.Submit(cross(cur), "f4", herald{}))
	println(dungnome.Submit(cross(cur), "p2", &book{entries: avl.NewTree()}))
	println(dungnome.Submit(cross(cur), "f5", &bank{bal: avl.NewTree()}))

	tok, ledger := grc20.NewToken("Gnome Gold", "GNOME", 0, 0, cur)
	if err := ledger.Mint(address(hero), 1000); err != nil {
		panic(err)
	}
	println(dungnome.Submit(cross(cur), "f6", tok))

	println(dungnome.Submit(cross(cur), "f7", &keeper{owner: chain.PackageAddress(floors + "f7"), motto: "silence"}))
	println(dungnome.Submit(cross(cur), "p3", &treasury{owner: chain.PackageAddress(floors + "p3"), bal: avl.NewTree()}))

	println(dungnome.Cleared(hero, "o2"), dungnome.Cleared(hero, "p3"), dungnome.XP(hero), dungnome.Level(hero))

	// Certificates are claimed from the wallet.
	testing.SetRealm(testing.NewUserRealm(address(hero)))
	println(dungnome.ClaimCertificate(cross(cur), "act2"))
	println(dungnome.ClaimCertificate(cross(cur), "act3"))
	println(certs.BalanceOf(address(hero)), certs.Has(address(hero), "act1"), certs.Has(address(hero), "act3"))
}

// Output:
// welcome to the tower, g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// cleared f1
// cleared f2
// cleared f3
// cleared f4
// cleared p2
// cleared f5
// cleared f6
// cleared f7
// cleared p3
// false true 1900 7
// certificate act2:g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// certificate act3:g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// 2 false true
