// Solusi referensi F1 (The Greeting Hall) untuk Dungnome v1.
package f1

import "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v1"

type greeter struct{}

// Greet memenuhi interface Greeter milik lantai F1.
func (greeter) Greet(name string) string { return "Hello, " + name + "!" }

// Submit: dipanggil pemain (MsgCall). Meneruskan solusi ke Dungnome.
func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f1", greeter{})
}
