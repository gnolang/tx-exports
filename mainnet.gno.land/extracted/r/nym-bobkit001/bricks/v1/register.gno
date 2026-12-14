package bricks

import "gno.land/r/nt/grc20reg/v0"

// On gno.land mainnet BRICK is listed in the token registry, so wallets
// can show it. scripts/build-deploy.sh adds this file only when building
// for gnoland-1; the onyx copy is not registered.
func init(cur realm) {
	grc20reg.Register(cross(cur), Token, "")
}
