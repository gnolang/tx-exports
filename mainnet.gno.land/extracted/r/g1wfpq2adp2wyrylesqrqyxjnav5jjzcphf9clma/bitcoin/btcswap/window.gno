package btcswap

import (
	"time"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

// Payment windows are measured in Bitcoin work, not in block heights.
//
// On testnet4 anyone may mine a minimum-difficulty block in minutes. Counting heights let runs of
// those (often empty) blocks use a window up before a real block could include the payment. The
// relay already counts confirmations by work, in units of one block at the period's difficulty, so
// windows read it too: PayWindow is about that many real blocks on either network (exactly that many
// blocks on mainnet), minimum-difficulty blocks add next to nothing, and a stalled network adds
// nothing. A window opens at the relay's best block at that moment (height and hash).

const (
	MaxRelayLag  = 3 * 60 * 60 // seconds: no window opens while the relay's best block is older than this
	BlockSpacing = 600         // seconds per Bitcoin block, to turn the relay's lag into blocks
)

// windowFor returns how many blocks a window opened now gets. A lagging relay opens windows at a
// block that is already in the real chain's past, so a payment made at once could be mined after
// the window: the window is longer by the lag, and ok is false when the relay is far behind.
func windowFor(blocks uint64) (window uint64, ok bool) {
	lag := time.Now().Unix() - int64(btcrelay.TipTime())
	if lag > MaxRelayLag {
		return 0, false
	}
	if lag > 0 {
		blocks += uint64(lag / BlockSpacing)
	}
	return blocks, true
}

// used returns how much of the window opened at (height, hash) has gone by, in blocks of work: the
// work mined on top of that block.
//
// When the relay reports no work on top of that block, the block left the best chain in a reorg
// (cheap on testnet4 when it was itself a minimum-difficulty block), the relay no longer stores it,
// or nothing but easy blocks came since. The window then counts heights, as windows did before.
// Heights run at least as fast as work, so forcing a reorg never lengthens a window; and a window
// whose first block was pruned is not over for that reason alone, which would expire paid ones.
// Payments stay provable only while the relay stores their block, so a relay should keep more
// blocks than its longest window and grace together (see btcrelay's network configs).
func used(height uint64, hash string) uint64 {
	tip, _ := btcrelay.Tip()
	if tip <= height {
		return 0
	}
	if d := btcrelay.Confirmations(height, hash); d > 0 {
		return d - 1
	}
	return tip - height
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
	d := btcrelay.Confirmations(wHeight, wHash)
	if d == 0 {
		// A confirmed payment means real work came after the window opened, so its first block is
		// gone from the best chain (reorged or pruned): count heights instead, as used does.
		if !btcrelay.VerifyTx(txid, height, proofHex, index, minConf) {
			return false, false
		}
		if height-wHeight > blocks {
			return false, true
		}
		return true, false
	}
	if d > blocks && d-blocks > need {
		need = d - blocks
	}
	if btcrelay.VerifyTx(txid, height, proofHex, index, need) {
		return true, false
	}
	return false, need > minConf && btcrelay.VerifyTx(txid, height, proofHex, index, minConf)
}
