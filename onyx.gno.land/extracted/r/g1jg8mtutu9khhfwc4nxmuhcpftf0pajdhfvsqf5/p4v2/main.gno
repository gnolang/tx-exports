package p4v2

type Counter struct{ N int }

func (c *Counter) Inc() { c.N += 1 }

var M = map[string]Counter{"k": Counter{N: 1}}

func Get(k string) int { return M[k].N }

// BumpCross is the Go-legal copy-in/copy-out equivalent of the
// map-entry pointer-method form, used as the control.
func BumpCross(cur realm, k string) int {
	c := M[k]
	c.Inc()
	M[k] = c
	return M[k].N
}

func Render(path string) string { return "p4v2" }
