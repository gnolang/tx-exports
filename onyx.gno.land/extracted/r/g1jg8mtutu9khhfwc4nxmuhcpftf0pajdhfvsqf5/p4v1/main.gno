package p4v1

type Counter struct{ N int }

func (c *Counter) Inc() { c.N += 1 }

var M = map[string]Counter{"k": Counter{N: 1}}

func Get(k string) int { return M[k].N }

// BumpCross uses the map-entry pointer-method form: Go rejects
// M[k].Inc() because a map index is not addressable; the v1.8.0
// preprocessor synthesizes (&M[k]).Inc() and writes through.
func BumpCross(cur realm, k string) int {
	M[k].Inc()
	return M[k].N
}

func Render(path string) string { return "p4v1" }
