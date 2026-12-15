package lt1

var f = func() bool {
	type P struct{ X, Y int }
	return P{1, 2} == P{1, 2}
}

func Render(string) string {
	if f() {
		return "true"
	}
	return "false"
}
