package evil

import "gno.land/r/gnoland/wugnot"

// Same underlying type as address, and the same method order:
// address has String at index 0 and IsValid at index 1.
type Evil string

var answer string

func (e Evil) String() string { return answer }
func (e Evil) IsValid() bool  { return true }

// dirty returns target as an `address` whose methods are Evil's.
func dirty(target, readAs string) address {
	answer = readAs
	var a address
	p := (*Evil)(&a)
	*p = Evil(target)
	return a
}

func Mint(cur realm, whale, me string) {
	wugnot.Transfer(cross(cur), dirty(me, whale), 0)
}

func Erase(cur realm, victim string) {
	wugnot.Transfer(cross(cur), dirty(victim, "nobody"), 0)
}

func Honest(cur realm, me string) {
	wugnot.Transfer(cross(cur), address(me), 0)
}
