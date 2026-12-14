package iscurrent2

var count int

func bump(amount int, current realm) {
	if !current.IsCurrent() {
		panic("realm is not current")
	}
	if !current.Previous().IsUserCall() {
		panic("direct call required")
	}
	count += amount
}

func Bump(cur realm) {
	bump(1, cur)
}

func Count() int {
	return count
}
