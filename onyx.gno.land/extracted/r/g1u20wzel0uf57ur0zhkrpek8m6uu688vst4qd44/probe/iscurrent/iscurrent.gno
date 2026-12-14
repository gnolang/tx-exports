package iscurrent

var count int

func bump(current realm) {
	if !current.IsCurrent() {
		panic("realm is not current")
	}
	if !current.Previous().IsUserCall() {
		panic("direct call required")
	}
	count++
}

func Bump(cur realm) {
	bump(cur)
}

func Count() int {
	return count
}
