package plocal

func Probe() int {
	type seg struct {
		n int
	}
	s := []seg{{1}, {2}}
	return s[0].n + s[1].n
}
