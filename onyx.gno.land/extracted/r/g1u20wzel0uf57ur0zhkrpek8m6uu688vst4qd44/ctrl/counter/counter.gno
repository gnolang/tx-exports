package counter

var count int

func Bump(cur realm) {
	count++
}

func Count() int {
	return count
}
