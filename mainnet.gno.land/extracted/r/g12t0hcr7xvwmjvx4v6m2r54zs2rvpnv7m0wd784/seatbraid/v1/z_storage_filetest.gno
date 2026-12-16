// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_storage

package z_storage

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const roster = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
	"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")))
	seatbraid.Create(cross(cur), "storage-check", "Storage Check", 130, roster)
	println(seatbraid.Header(address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"), "storage-check"))
}

// Output:
// seatbraid/v1|g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm|storage-check|Storage Check|130|2|false|0

// Storage:
// gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1: 138576
// gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_storage: 0
