// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_rank_at_close

package z_rank_at_close

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const (
	hostAddr = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	adaAddr  = address("g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h")
	roster   = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
		"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"
)

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(hostAddr))
	seatbraid.Create(cross(cur), "at-close", "At Close", 120, roster)

	testing.SetHeight(120)
	testing.SetRealm(testing.NewUserRealm(adaAddr))
	seatbraid.Rank(cross(cur), hostAddr, "at-close", 0, "2")
}

// Error:
// Rank: exchange is closed
