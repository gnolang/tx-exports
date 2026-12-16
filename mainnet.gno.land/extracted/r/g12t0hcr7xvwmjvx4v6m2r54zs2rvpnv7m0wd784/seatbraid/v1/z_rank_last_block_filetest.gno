// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_rank_last_block

package z_rank_last_block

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
	seatbraid.Create(cross(cur), "last-block", "Last Block", 120, roster)

	testing.SetHeight(119)
	testing.SetRealm(testing.NewUserRealm(adaAddr))
	seatbraid.Rank(cross(cur), hostAddr, "last-block", 0, "2")
	println(seatbraid.SeatRow(hostAddr, "last-block", 1))
}

// Output:
// seatbraid/v1|1|g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h|Printmaking|2|1|0|0
