package michihack

import (
	"encoding/base64"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
)

// No two cats look alike. One bit per look is enough to check it.
var (
	taken     = make([]byte, kit.Looks/8)
	takenLook int
)

// uniqueLook returns the first free look from dna on and marks it as taken.
// Once all of them exist, which takes 9,216 cats, looks start to repeat and
// only the number tells two cats apart.
func uniqueLook(dna uint64) uint64 {
	if takenLook == kit.Looks {
		return dna
	}
	for {
		i := dna % kit.Looks
		if taken[i/8]&(1<<(i%8)) == 0 {
			taken[i/8] |= 1 << (i % 8)
			takenLook++
			return dna
		}
		dna++
	}
}

func catImage(c *cat) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(kit.DrawCat(c.dna, c.crown)))
}
