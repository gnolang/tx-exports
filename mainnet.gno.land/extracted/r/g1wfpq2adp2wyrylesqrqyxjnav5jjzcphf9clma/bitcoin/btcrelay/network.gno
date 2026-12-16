package btcrelay

import btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"

// Network: Bitcoin mainnet, for the Gno.land mainnet (gnoland-1) deployment that takes real bitcoin.
// Deployed by scripts/deploy_onyx.sh with NETWORK=mainnet-gnoland.
//
// Every stored header locks a storage deposit (about 0.3 GNOT each at 100 ugnot per byte), so the
// window is no larger than it has to be: longer than any payment window and its grace together.
// The longest is btcpay's and btcwall's, 12 blocks + up to 18 for the relay's lag + 36 of grace = 66.
// A payment therefore stays provable for as long as it may still be submitted.
//
// Checkpoint: block 979776 (00000000000000000000c067ef208d790c0c7412a13491415298d39117cb8324),
// the first block of a difficulty period (979776 % 2016 == 0).
const (
	keepWindow = 72 // blocks kept; older ones are pruned (about half a day)
	pruneSlack = 8  // prune only once this many extra blocks pile up, so deletes are batched

	checkpointHeight = 979776
	checkpointHeader = "00e0a628f35c793db65a724843b054e894fe3aca2b233df807b90100000000000000000007c800182295e6278f4f7478317b213d1b542c2dde120eafe214855d495c94add8f41c6b09170217400abc28"
)

var params = btcspv.Mainnet()

// Timestamps of blocks 979766..979775 (the 10 before the checkpoint), so the
// median-time-past rule sees full 11-block windows from the first header on.
var checkpointPrevTimes = []uint32{
	1797056289, 1797058097, 1797058199, 1797058689, 1797058750,
	1797058879, 1797059128, 1797059305, 1797059633, 1797059766,
}
