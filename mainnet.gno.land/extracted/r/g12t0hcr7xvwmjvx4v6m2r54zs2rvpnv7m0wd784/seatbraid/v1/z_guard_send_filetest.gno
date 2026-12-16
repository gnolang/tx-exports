// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_guard_send
// SEND: 1ugnot

package z_guard_send

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const roster = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
	"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")))
	seatbraid.Create(cross(cur), "print-fair", "Print Fair", 130, roster)
}

// Error:
// Create: attached coins are not accepted
