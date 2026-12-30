package imara

import "chain"

// Instance configuration. scripts/build-instances.sh rewrites the kind for the
// demo instance; the live instance keeps the Clarion price source.
const (
	InstanceKind  = "live" // "live" (Clarion price) or "demo" (deployer-set DemoFeed)
	ClarionSymbol = "GNOT/USD"
)

// Council signers. All three are held by Kene until the move to a multisig
// with outside signers. The placeholders map to package addresses nobody
// controls; the real addresses must be written in before any deploy, and the
// deploy check refuses while a placeholder is left.
const (
	CouncilSigner1 = "g1hept5w9kpy9ja48fen5h8q5xl7jg7k2jch9fhf"
	CouncilSigner2 = "g1uqfthka7l7as388wtnm3hmhg92d96mgecdfgzy"
	CouncilSigner3 = "g1jucmhsnchw3c33k8t53w3mdemf372nn783wfm6"
)

// Treasury: Kene's imara-treasury address (28 Dec 2026). Takes 20% of fees.
const TreasuryAddress = "g1snsp2tm0fx9f4kkfxwrusem84prvt7l00fzyks"

func signerAddress(s string) address {
	if len(s) > 6 && s[:6] == "UNSET_" {
		return chain.PackageAddress("gno.land/r/imara/unset/" + s)
	}
	return address(s)
}
