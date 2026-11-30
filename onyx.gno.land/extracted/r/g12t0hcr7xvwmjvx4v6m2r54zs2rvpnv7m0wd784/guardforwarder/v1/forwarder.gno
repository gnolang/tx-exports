package guardforwarder

import seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"

const targetRealm = "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"

func Forward(cur realm, realmPath string, host address, slug string, revision uint32, choices string) {
	if realmPath != targetRealm {
		panic("unexpected realm: " + realmPath)
	}
	seatbraid.Rank(cross(cur), host, slug, revision, choices)
}
