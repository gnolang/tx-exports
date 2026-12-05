// Solusi referensi F1 (The Greeting Hall). Di-deploy oleh wallet uji
// hero-alice ke gno.land/r/g1cdvhlxw4kh6ffejcqf53pc356nj6pa2s8z6ppg/dungeon/f1.
package f1

import "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome"

type greeter struct{}

// Greet memenuhi interface Greeter milik lantai F1.
func (greeter) Greet(name string) string { return "Hello, " + name + "!" }

// Submit: dipanggil pemain (MsgCall). Meneruskan solusi ke Dungnome.
func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f1", greeter{})
}
