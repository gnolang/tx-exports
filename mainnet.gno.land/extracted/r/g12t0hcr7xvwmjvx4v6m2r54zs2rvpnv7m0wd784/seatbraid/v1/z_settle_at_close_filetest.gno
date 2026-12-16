// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_settle_at_close

package z_settle_at_close

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const (
	hostAddr = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	roster   = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
		"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"
)

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(hostAddr))
	seatbraid.Create(cross(cur), "settle-at-close", "Settle At Close", 120, roster)

	testing.SetHeight(120)
	testing.SetRealm(testing.NewUserRealm(hostAddr))
	seatbraid.Settle(cross(cur), hostAddr, "settle-at-close")
	println(seatbraid.Header(hostAddr, "settle-at-close"))
}

// Output:
// seatbraid/v1|g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm|settle-at-close|Settle At Close|120|2|true|1
