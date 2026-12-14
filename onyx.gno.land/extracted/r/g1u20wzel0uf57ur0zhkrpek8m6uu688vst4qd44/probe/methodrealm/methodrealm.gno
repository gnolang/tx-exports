package methodrealm

type Counter struct {
	n int
}

var counter = &Counter{}

func (c *Counter) bump(current realm) {
	if !current.Previous().IsUserCall() {
		panic("direct call required")
	}
	c.n++
}

func Bump(cur realm) {
	counter.bump(cur)
}

func Count() int {
	return counter.n
}
