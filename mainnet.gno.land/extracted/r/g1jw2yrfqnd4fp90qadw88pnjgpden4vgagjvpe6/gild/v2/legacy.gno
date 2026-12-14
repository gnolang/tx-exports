package gild

// Mainnet version of gild/v2/legacy.gno. Gild starts fresh on mainnet, so there
// are no earlier boards to count and nothing to import.

// legacyCompleted returns 0: no earlier boards on mainnet.
func legacyCompleted(addr address) int { return 0 }

// legacyEarned returns 0: no earlier boards on mainnet.
func legacyEarned(addr address) int64 { return 0 }
