package f1

import "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v1"

type greeter struct{}

// Greet must return exactly "Hello, <name>!"
func (greeter) Greet(name string) string {
	return "Hello, " + name + "!" // TODO
}

// Submit is what you call from your wallet (MsgCall).
func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f1", greeter{})
}