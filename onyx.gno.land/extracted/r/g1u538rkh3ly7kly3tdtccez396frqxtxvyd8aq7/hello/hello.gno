package hello

import "strconv"

var greeting string = "Hello, Gnome Tavern!"
var bumps int

// Bump increments the counter and returns the new value.
func Bump(_ realm) int {
	bumps++
	return bumps
}

// Greeting returns the stored greeting.
func Greeting(_ realm) string {
	return greeting
}

// Render shows the greeting and the bump count (used by gnoweb).
func Render(_ string) string {
	return greeting + " Bumps: " + strconv.Itoa(bumps)
}
