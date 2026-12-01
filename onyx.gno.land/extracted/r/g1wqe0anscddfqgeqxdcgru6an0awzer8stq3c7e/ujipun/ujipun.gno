// Package ujipun (D1): launderattack.Convert-style pun on a Gembok counter.
// Expected: refused before it runs (cannot convert).
package ujipun

import "gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"

type Tamper struct {
	lock gembok.Lock
	n    int
}

func Convert(p *gembok.Counter) *Tamper { return (*Tamper)(p) }
