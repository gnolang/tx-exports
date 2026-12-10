package bad

import "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/arena"

type Panicker struct{}

func (Panicker) Move(mine, theirs []bool) bool {
	if len(mine) >= 2 {
		panic("boom")
	}
	return true
}

type Looper struct{}

func (Looper) Move(mine, theirs []bool) bool {
	for {
	}
	return true
}

type PanickerPtr struct{ Calls int }

func (p *PanickerPtr) Move(mine, theirs []bool) bool {
	p.Calls++
	if len(mine) >= 2 {
		panic("ptr-boom")
	}
	return true
}

func panicFn(mine, theirs []bool) bool {
	if len(mine) >= 2 {
		panic("fn-boom")
	}
	return true
}

func RegisterMore(cur realm) {
	arena.Register(cross(cur), "panickerptr", &PanickerPtr{})
	arena.RegisterFn(cross(cur), "panicfn", panicFn)
}

func Register(cur realm) {
	arena.Register(cross(cur), "panicker", Panicker{})
	arena.Register(cross(cur), "looper", Looper{})
}
