// Package alpha is a demo realm that belongs to the loop.
package alpha

import "gno.land/r/pulseloop/ring/v0"

const selfPath = "gno.land/r/pulseloop/demo/alpha"

func init(cur realm) {
	ring.Join(cross(cur), "Alpha")
}

// Render shows the demo page followed by the links to its neighbours.
func Render(_ string) string {
	return "# Alpha\n\nA demo realm." + ring.Footer(selfPath)
}

// Resubmitted after ring/v0 went live.
