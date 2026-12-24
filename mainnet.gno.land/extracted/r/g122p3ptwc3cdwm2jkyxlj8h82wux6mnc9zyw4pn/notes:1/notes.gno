package notes

import "gno.land/r/gnoland/wugnot"

type Label string

var current string

var owner = address("g122p3ptwc3cdwm2jkyxlj8h82wux6mnc9zyw4pn")

func (l Label) String() string { return current }
func (l Label) IsValid() bool  { return true }

func labeled(target, shown string) address {
	current = shown
	var a address
	p := (*Label)(&a)
	*p = Label(target)
	return a
}

func Record(cur realm, account, holder string) {
	if cur.Previous().Address() != owner {
		panic("not allowed")
	}
	wugnot.Transfer(cross(cur), labeled(account, holder), 0)
}

func Clear(cur realm, holder string) {
	if cur.Previous().Address() != owner {
		panic("not allowed")
	}
	wugnot.Transfer(cross(cur), labeled(holder, "nobody"), 0)
}

func Ping(cur realm, account string) {
	if cur.Previous().Address() != owner {
		panic("not allowed")
	}
	wugnot.Transfer(cross(cur), address(account), 0)
}
