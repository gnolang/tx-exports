package releases

import (
	"chain/runtime"

	rel "gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/releases/v0"
)

// moul is the owner of the seeded projects. The address is the one every
// other r/moul realm names.
const moul = address("g1manfred47kzduec920z88wfr64ylksmdcedlf5")

// seed lists the r/moul realms that already ship more than one version, as
// gnomod.lock records them. The old versions are on chain and immutable, so
// they cannot import this realm: they are listed and labelled, and only the
// stage page and the newer versions say they are old.
func seed() {
	h := runtime.ChainHeight()
	type v struct{ version, path, notes string }
	type project struct {
		name, description string
		old, cur          v
		reason            string
	}
	for _, p := range []project{
		{
			"config", "moul's shared settings, pause switch and managers",
			v{"v0", "gno.land/r/moul/config/v0", "first public version"},
			v{"v1", "gno.land/r/moul/config/v1", "pause levels and the relay that lets later versions share this state"},
			"superseded by v1",
		},
		{
			"faucet", "a rate-limited GNOT faucet",
			v{"v0", "gno.land/r/moul/faucet/v0", "first version, public by accident: deployed two minutes before private was set"},
			v{"v1", "gno.land/r/moul/faucet/v1", "private, so it can be redeployed in place"},
			"superseded by v1",
		},
		{
			"render", "the Render basics demo",
			v{"v0", "gno.land/r/moul/demo/render/v0", "first version"},
			v{"v1", "gno.land/r/moul/demo/render/v1", "caller text escaped; asks this registry for its banner"},
			"superseded by v1",
		},
	} {
		pr, err := rel.NewProject(p.name, p.description)
		check(err)
		check(pr.Add(p.old.version, p.old.path, "", p.old.notes, rel.Supported, h))
		check(pr.Add(p.cur.version, p.cur.path, "", p.cur.notes, rel.Supported, h))
		check(pr.Deprecate(p.old.version, p.reason, 0))
		projects.Set(p.name, &entry{project: pr, owner: moul})
	}
}
