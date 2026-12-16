// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_guard_forwarded

package z_guard_forwarded

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const roster = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
	"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker"))
	seatbraid.Create(cross(cur), "print-fair", "Print Fair", 130, roster)
}

// Error:
// Create: direct user call required
