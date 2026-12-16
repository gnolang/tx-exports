// Package antisnipe decides whether a bonding buy falls inside the anti-snipe
// window (D12). The window is measured in BLOCKS, not seconds: Onyx blocks are
// ~3.8 s, so "~3 seconds" is less than one block. Default: 2 blocks (≈7.6 s) —
// the launch block plus the next one.
//
// The creator's first buy happens inside the launch transaction itself and is
// exempt; any other buyer inside the window pays 99% in total (see fees).
// Anti-snipe applies ONLY to bonding buys inside the Tapster realm and never to
// token transfers.
package antisnipe

const DefaultBlocks = int64(2)

// Window describes one token's anti-snipe window.
type Window struct {
	LaunchHeight int64
	Blocks       int64
	Creator      address
}

// Active reports whether height is inside the window.
func (w Window) Active(height int64) bool {
	if w.Blocks <= 0 {
		return false
	}
	return height >= w.LaunchHeight && height < w.LaunchHeight+w.Blocks
}

// Applies reports whether a buy by buyer at height pays the anti-snipe tax.
func (w Window) Applies(buyer address, height int64) bool {
	return buyer != w.Creator && w.Active(height)
}
