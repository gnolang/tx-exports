package lt0

type P struct{ X, Y int }

var f = func() bool {
	return P{1, 2} == P{1, 2}
}

func Render(string) string {
	if f() {
		return "true"
	}
	return "false"
}
