package nxatk

import "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/nx0"

// Pwn calls the victim realm's crossing function. The transaction's -send
// envelope is credited to THIS realm, not to nx0.
func Pwn(cur realm) int64 {
	return nx0.BurnHome(cross(cur))
}

func Render(path string) string { return "nxatk" }
