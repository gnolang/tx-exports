package probeb

import "gno.land/p/nt/ufmt/v0"

func row(id uint64) (r string) {
	defer func() {
		if x := recover(); x != nil {
			r = ufmt.Sprintf("| #%d | unavailable: %v |\n", id, x)
		}
	}()
	if id%2 == 0 {
		panic("even")
	}
	return ufmt.Sprintf("| #%d | ok |\n", id)
}

func Render(string) string {
	out := ""
	for i := uint64(0); i < 3; i++ {
		out += row(i)
	}
	return out
}
