package btcwall

import "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"

// Payment windows are measured in Bitcoin work, not in block heights.
//
// On testnet4 anyone may mine a minimum-difficulty block in minutes. Counting heights let runs of
// those (often empty) blocks use a window up before a real block could include the payment. The
// relay already counts confirmations by work, in units of one block at the period's difficulty, so
// windows read it too: PayWindow is about that many real blocks on either network (exactly that many
// blocks on mainnet), minimum-difficulty blocks add next to nothing, and a stalled network adds
// nothing. A window opens at the relay's best block at that moment (height and hash).

const expiredLong = ^uint64(0) >> 1

// used returns how much of the window opened at (height, hash) has gone by, in blocks of work: the
// work mined on top of that block. A window whose block the relay no longer stores ran out long ago.
// One whose block left the best chain in a reorg counts as unused until that block's height is
// pruned (about a day), which only ever errs in the payer's favour.
func used(height uint64, hash string) uint64 {
	tip, _ := btcrelay.Tip()
	if tip <= height {
		return 0
	}
	if lowest, _ := btcrelay.Window(); height < lowest {
		return expiredLong
	}
	if d := btcrelay.Confirmations(height, hash); d > 0 {
		return d - 1
	}
	return 0
}

// blocksLeft is how many blocks of work remain in a window of size blocks.
func blocksLeft(height uint64, hash string, blocks uint64) uint64 {
	if u := used(height, hash); u < blocks {
		return blocks - u
	}
	return 0
}

// checkPaid verifies a payment's Merkle proof against the relay and reports whether it has minConf
// confirmations and was mined within blocks blocks of work after the window opened at (wHeight,
// wHash). late is true when the payment is proven and confirmed but was mined after that. The caller
// checks that height is above wHeight.
func checkPaid(txid string, height uint64, proofHex string, index uint32, wHeight uint64, wHash string, blocks, minConf uint64) (ok, late bool) {
	// The payment's block is within the window when the work on top of it is at least the work on
	// top of the window's first block, minus the window.
	need := minConf
	if d := btcrelay.Confirmations(wHeight, wHash); d > blocks && d-blocks > need {
		need = d - blocks
	}
	if btcrelay.VerifyTx(txid, height, proofHex, index, need) {
		return true, false
	}
	return false, need > minConf && btcrelay.VerifyTx(txid, height, proofHex, index, minConf)
}
