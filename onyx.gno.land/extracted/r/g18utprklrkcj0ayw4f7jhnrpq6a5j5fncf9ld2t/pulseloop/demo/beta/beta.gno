// Package beta is a demo realm that belongs to the loop.
package beta

import "gno.land/r/pulseloop/ring/v0"

const selfPath = "gno.land/r/pulseloop/demo/beta"

func init(cur realm) {
	ring.Join(cross(cur), "Beta")
}

// Render shows the demo page followed by the links to its neighbours.
func Render(_ string) string {
	return "# Beta\n\nA demo realm." + ring.Footer(selfPath)
}
