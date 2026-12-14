// Package livejoin is a demo realm that joins the loop when it is deployed.
package livejoin

import "gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v1"

const (
	selfPath = "gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/demo/v1/livejoin"
	owner    = address("g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t")
)

func init(cur realm) {
	ring.Join(cross(cur), "Livejoin")
}

// LeaveLoop removes this realm from the loop. Only the owner can call it.
func LeaveLoop(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner can leave the loop")
	}
	ring.Leave(cross(cur))
}

// Render shows the demo page followed by the links to its neighbours.
func Render(_ string) string {
	return "# Livejoin\n\nA demo realm." + ring.Footer(selfPath)
}
