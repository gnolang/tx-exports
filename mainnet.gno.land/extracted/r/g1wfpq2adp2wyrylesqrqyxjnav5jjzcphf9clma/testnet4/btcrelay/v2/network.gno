package btcrelay

import btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"

// Network: Bitcoin testnet4 (BIP94), for the Gno.land mainnet (gnoland-1) deployment.
// Deployed by scripts/deploy_onyx.sh with NETWORK=testnet4-gnoland.
//
// The window is small because every stored header locks a storage deposit
// (about 0.3 GNOT each at 100 ugnot per byte). 24 blocks still cover a 12-block
// payment window plus confirmations; the relay bot settles payments within minutes.
//
// Checkpoint: block 165312 (00000000000000004039f8aed9a0851c669a4529ecfaef7d92bd3f95f592ad8d),
// the first block of a difficulty period (165312 % 2016 == 0).
const (
	keepWindow = 24 // blocks kept; older ones are pruned (a few hours on testnet4)
	pruneSlack = 8  // prune only once this many extra blocks pile up, so deletes are batched

	checkpointHeight = 165312
	checkpointHeader = "002059228a5dd71c4faa4a3fa022956e745ece589bf7c7d37e82716b8caf330400000000ba9842a9bdff8ac68da590bd1d16a185e484a745520b97297a63f31aeceba08bb9a2166bd7cc01194931bc61"
)

var params = btcspv.Testnet4()

// Timestamps of blocks 165302..165311 (the 10 before the checkpoint), so the
// median-time-past rule sees full 11-block windows from the first header on.
var checkpointPrevTimes = []uint32{
	1796643551, 1796644752, 1796645953, 1796647154, 1796643552,
	1796644753, 1796645954, 1796647155, 1796644754, 1796645955,
}
