package btcrelay

import btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"

// Network: Bitcoin testnet4 (BIP94). Deployed by scripts/deploy_onyx.sh with NETWORK=testnet4.
//
// Checkpoint: block 163296 (0000000000000001c50ce8b6b6d8155642a4efb83168c9f792f2efe3ef997ebe),
// the first block of a difficulty period (163296 % 2016 == 0).
const (
	keepWindow = 144 // blocks kept; older ones are pruned (one to two days on testnet4)

	checkpointHeight = 163296
	checkpointHeader = "00807824d7fa04e54bdcc3da841205b14a611cdf6091ff55f11d1254ebf5c103000000007a1ef7cfcf50687cdaf22cf625f757d7f4cc846a8c5b110aad72f1aa4ea8465609b6066bed150219065a8b4c"
)

var params = btcspv.Testnet4()

// Timestamps of blocks 163286..163295 (the 10 before the checkpoint), so the
// median-time-past rule sees full 11-block windows from the first header on.
// Testnet4 timestamps go backwards often (min-difficulty blocks are dated
// 20 minutes ahead), so a shorter window would reject valid blocks.
var checkpointPrevTimes = []uint32{
	1795600126, 1795601327, 1795598925, 1795600126, 1795601327,
	1795602528, 1795600126, 1795600127, 1795601328, 1795602529,
}
