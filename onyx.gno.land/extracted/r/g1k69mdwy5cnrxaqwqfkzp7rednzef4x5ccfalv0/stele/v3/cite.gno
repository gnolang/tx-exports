package stele

import "gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/receipt"

// IsCertified reports whether a capture has at least one certified receipt.
func IsCertified(captureID uint64) bool {
	record, ok := captures.Get(captureKey(captureID)).(*CaptureRecord)
	return ok && record.LastWindow != 0
}

// Content returns the latest certified receipt of a capture. false means the
// capture does not exist or has no certified receipt yet.
func Content(captureID uint64) (receipt.Receipt, bool) {
	record, ok := captures.Get(captureKey(captureID)).(*CaptureRecord)
	if !ok {
		return receipt.Receipt{}, false
	}
	return ReceiptAt(captureID, record.LastWindow)
}

// LastText returns the latest certified receipt that saw the text available,
// even if a later receipt says it was deleted. false means no text was ever
// certified for the capture.
func LastText(captureID uint64) (receipt.Receipt, bool) {
	record, ok := captures.Get(captureKey(captureID)).(*CaptureRecord)
	if !ok {
		return receipt.Receipt{}, false
	}
	return ReceiptAt(captureID, record.LastTextWindow) // no receipt has window 0
}

// ReceiptAt returns the certified receipt of one capture window. false means
// there is none.
func ReceiptAt(captureID uint64, windowStart int64) (receipt.Receipt, bool) {
	tree := captureReceipts(captureID, false)
	if tree == nil {
		return receipt.Receipt{}, false
	}
	stored, ok := tree.Get(windowKey(windowStart)).(*Receipt)
	if !ok {
		return receipt.Receipt{}, false
	}
	record := getCapture(captureID)
	out := receipt.Receipt{
		CaptureID:   captureID,
		URL:         record.URL,
		WindowStart: stored.WindowStart,
		Status:      stored.Status,
		NormVersion: stored.NormVersion,
		TextHash:    stored.TextHash,
		Text:        stored.Text,
		TextOnChain: stored.TextOnChain,
	}
	for i := 0; i+96 <= len(stored.Attestations); i += 96 {
		var key [32]byte
		copy(key[:], stored.Attestations[i:i+32])
		out.Witnesses = append(out.Witnesses, key)
	}
	return out, true
}
