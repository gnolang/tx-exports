package f1

import "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"

type greeter struct{}

func (greeter) Greet(name string) string { return "Hello, " + name + "!" }

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f1", greeter{})
}
