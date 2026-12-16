package bchrelay

// Written by scripts/gen_bch_relay_fixtures.py --checkpoint 981890.
//
// Checkpoint: Bitcoin Cash block 981890
// (0000000000000000017ead80786e28ab8fec574c51bec5b6aea2e8fe33d8e544).
// Any block after ASERT began (661,647) can be one: its difficulty follows from its height and its
// parent's time.
//
// Every stored header locks about 0.32 GNOT of storage deposit, so the window is short: long enough
// for 10 confirmations and for any reorg a Bitcoin Cash node accepts (10 blocks).
const (
	keepWindow = 36 // blocks kept; older ones are pruned (about 6 hours)
	pruneSlack = 6  // prune only once this many extra blocks pile up, so deletes are batched

	checkpointHeight = 981890
	checkpointHeader = "000000201e0237c0198553d2beb27b347dea289a7829723fad6984010000000000000000c2834ae10809a7ddd2e6cc3a6afdc01c436cc90cc4d003c2a22c173052d06c1143d5216b6a0d0218689e834a"
)

// Timestamps of the 10 blocks before the checkpoint, so the median-time-past rule sees full
// 11-block windows from the first header on. The last one also fixes the checkpoint's difficulty.
var checkpointPrevTimes = []uint32{
	1797376519, 1797376525, 1797376724, 1797377136, 1797377696,
	1797378546, 1797378555, 1797378746, 1797378903, 1797378958,
}
