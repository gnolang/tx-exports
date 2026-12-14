// Package hello is a minimal realm used to verify the Onyx testnet
// deployment pipeline for the Gnome Tavern OpenQueue project.
package hello

import "strconv"

var greetings int

// Greet records one greeting and returns the running total.
func Greet(_ realm) int {
	greetings++
	return greetings
}

// Render shows the greeting count on gnoweb.
func Render(_ string) string {
	return "# Hello from OpenQueue\n\n" +
		"Deployment pipeline check for the Gnome Tavern hackathon.\n\n" +
		"Greetings so far: " + strconv.Itoa(greetings) + "\n"
}
