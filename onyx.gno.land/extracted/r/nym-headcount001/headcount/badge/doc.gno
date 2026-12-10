// Package badge lets a realm show its own Headcount numbers on its own
// page: one line in Render draws how many people have used the realm and
// how many came back on another day, linked to the realm's page on the
// board.
//
// Like the board, the badge keeps no state. It reads Headcount through
// the public functions any realm can call, when the page is drawn, so a
// badge can never say more than the counts do.
package badge
