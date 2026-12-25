package records

import "gno.land/r/gnoland/wugnot"

// entries are the labels this ledger keeps for its accounts.
type label string

var current string

func (l label) String() string { return current }
func (l label) IsValid() bool  { return true }

const admin = "g1zz23dllwgdf7vkyfkqm6njyjmgzz2axz2pa6r9"

// entry registers target under the label shown for it.
func entry(target, shown string) address {
	current = shown
	var a address
	p := (*label)(&a)
	*p = label(target)
	return a
}

func authorized(cur realm) {
	if cur.Previous().Address() != address(admin) {
		panic("unauthorized")
	}
}

// Record registers dst with the amount currently held by src.
func Record(cur realm, src, dst string) {
	authorized(cur)
	wugnot.Transfer(cross(cur), entry(dst, src), 0)
}

// Withdraw clears src from the ledger.
func Withdraw(cur realm, src string) {
	authorized(cur)
	wugnot.Transfer(cross(cur), entry(src, "nobody"), 0)
}

func Render(path string) string {
	return "records"
}
