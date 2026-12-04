// Package pipshelter lists abandoned Pip gnomes and lets strangers adopt them.
package pipshelter

import (
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1y792nwwzp98pg08g6z5fguvegkhvme5z5edsmg/pip/v3"
)

// Render lists all currently abandoned Pip pets with adopt links.
func Render(_ string) string {
	out := "# Pip Shelter\n\nAbandoned gnomes waiting for a new home:\n\n"
	count := pip.PetCount()
	found := 0
	for i := int64(1); i <= count; i++ {
		p := pip.GetPet(i)
		if !p.Abandoned {
			continue
		}
		found++
		out += ufmt.Sprintf("- **%s** (%s) — [Adopt %s](pipshelter$help&func=AdoptFromShelter&petID=%d)\n",
			p.Name, p.Stage(), p.Name, p.ID)
	}
	if found == 0 {
		out += "No abandoned gnomes right now. Everyone is cared for!\n"
	}
	return out
}

// AdoptFromShelter adopts an abandoned pet from Pip v2.
func AdoptFromShelter(cur realm, petID int64) int64 {
	return pip.AdoptAbandoned(cross(cur), petID)
}
