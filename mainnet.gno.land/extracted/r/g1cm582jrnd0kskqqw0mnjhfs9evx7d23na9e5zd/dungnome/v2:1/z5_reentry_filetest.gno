// PKGPATH: gno.land/r/g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/quest
// Re-entrancy: while the F5 trial runs the player's Deposit, the player calls
// Submit for F5 again. The floor must still be awarded only once.
package quest

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f1"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f2"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f3"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f4"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f5"
	_ "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p2"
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
var reentered bool

func (b *bank) Deposit(cur realm, amount int) {
	if !reentered {
		reentered = true
		println("inner:", dungnome.Submit(cross(cur), "f5", &bank{bal: avl.NewTree()}))
	}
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

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address(hero)))
	dungnome.Enter(cross(cur))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + hero + "/quest"))
	dungnome.Submit(cross(cur), "f1", greeter{})
	dungnome.Submit(cross(cur), "f2", shrine{})
	dungnome.Submit(cross(cur), "f3", &vault{t: avl.NewTree()})
	dungnome.Submit(cross(cur), "f4", herald{})
	dungnome.Submit(cross(cur), "p2", &book{entries: avl.NewTree()})
	before := dungnome.XP(hero)
	println("outer:", dungnome.Submit(cross(cur), "f5", &bank{bal: avl.NewTree()}))
	println("gained:", dungnome.XP(hero)-before, "clears:", dungnome.TotalClears())
}

// Output:
// inner: cleared f5
// outer: already cleared
// gained: 200 clears: 7
