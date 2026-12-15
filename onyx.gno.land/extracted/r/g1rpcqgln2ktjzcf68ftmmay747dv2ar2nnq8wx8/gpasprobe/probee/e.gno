package probee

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

// Row is exported but Render never calls it.
func Row(id uint64) string { return row(id) }

func Render(string) string {
	return "static only"
}
