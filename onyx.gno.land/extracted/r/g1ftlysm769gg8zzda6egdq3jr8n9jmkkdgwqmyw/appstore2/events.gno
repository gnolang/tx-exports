package appstore2

import "chain"

// emit records an event in the transaction result. Wallets, explorers and indexers can follow these
// without reading the realm's state: "AppPublished", "AppUpdated", "AppForked", "AppLiked", "AppUnpublished".
func emit(typ string, attrs ...string) {
	chain.Emit(typ, attrs...)
}
