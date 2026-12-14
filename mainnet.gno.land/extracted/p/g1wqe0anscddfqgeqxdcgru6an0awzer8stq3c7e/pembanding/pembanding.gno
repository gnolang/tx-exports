// Package pembanding ("for comparison") holds the two counters the Gembok
// demo compares against. Both are deliberately weak. Do not use them.
//
//   - Polos ("plain"): an ordinary /p/ counter with no guard. Whoever holds a
//     pointer can call Inc; borrow rule #2 writes into the realm that stores it.
//   - Implisit ("implicit", design A): guards with unsafe.CurrentRealm()
//     (the realm-context). It refuses direct foreign calls, but a callback
//     that the owner realm runs is still inside the owner's realm-context and
//     passes the check.
package pembanding

import "chain/runtime/unsafe"

// Polos is a counter with no owner check.
type Polos struct {
	n int
}

func (c *Polos) Inc()     { c.n++ }
func (c *Polos) Get() int { return c.n }

// Implisit is design A: the owner is the realm-context at construction.
type Implisit struct {
	owner string
	n     int
}

// NewImplisit records unsafe.CurrentRealm() as the owner.
func NewImplisit() *Implisit {
	return &Implisit{owner: unsafe.CurrentRealm().PkgPath()}
}

// Inc checks the realm-context, not a caller-supplied realm value.
func (c *Implisit) Inc() {
	got := unsafe.CurrentRealm().PkgPath()
	if c.owner == "" || got != c.owner {
		panic("pembanding.Implisit: Inc refused, realm-context " + got + " is not owner " + c.owner)
	}
	c.n++
}

func (c *Implisit) Get() int      { return c.n }
func (c *Implisit) Owner() string { return c.owner }
