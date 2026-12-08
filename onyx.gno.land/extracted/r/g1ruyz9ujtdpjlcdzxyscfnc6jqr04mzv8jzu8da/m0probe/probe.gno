// Package m0probe is a throwaway realm used once to time the Onyx package approval queue.
// Written 2026-12-08.
package m0probe

import "strconv"

var bumps int

func Bump(_ realm) int {
	bumps++
	return bumps
}

func Render(_ string) string {
	return "# m0probe\n\nbumps: " + strconv.Itoa(bumps) + "\n"
}
