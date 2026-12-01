// Package alpha is a demo realm that belongs to the loop.
package alpha

import "gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v0"

const (
	selfPath = "gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/demo/alpha"
	owner    = address("g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t")
)

// Join adds this realm to the loop. Only the owner can call it.
func Join(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner can join the loop")
	}
	ring.Join(cross(cur), "Alpha")
}

// Render shows the demo page followed by the links to its neighbours.
func Render(_ string) string {
	return "# Alpha\n\nA demo realm." + ring.Footer(selfPath)
}
