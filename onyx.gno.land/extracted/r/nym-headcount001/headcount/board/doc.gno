// Package board draws the pages of Headcount: every counted realm, and
// for each realm a picture of its users and its last thirty days.
//
// The board keeps no state. Everything it shows is read from the
// headcount realm through the same public functions any other realm can
// call, so a page can never say more than the counts do. Because it
// only reads, it can be replaced by a better board without touching a
// single count.
package board
