package invoices

// InvoiceRegistry is the contract between this storage realm and a logic
// version (invoices/v0, v1, ...). Versions implement it; this realm never
// import a version (that would be an import cycle).
//
// Mutating methods take (_ int, rlm realm): rlm is THIS realm's live context,
// which the version passes back to the storage primitives in store.gno.
// Holding rlm is the permission, so only register code you trust completely:
// with rlm a version can also build a banker for this realm's address.
//
// caller/payer is always the address that called this realm, resolved here,
// so a version never has to work out who is calling.
type InvoiceRegistry interface {
	InvoiceWriter
	InvoiceReader
}

type InvoiceWriter interface {
	Create(_ int, rlm realm, merchant address, args CreateArgs) uint64
	// denom/sent is the single native coin this realm received in this call.
	Pay(_ int, rlm realm, payer address, id uint64, denom string, sent int64)
	// PayToken pays in a GRC20 token: amount is drawn from payer's allowance
	// to this realm (nothing was received yet; the version pulls it).
	PayToken(_ int, rlm realm, payer address, id uint64, amount int64)
	Cancel(_ int, rlm realm, caller address, id uint64)
	Confirm(_ int, rlm realm, caller address, id uint64)
	// Settle: the merchant declares a part-paid, expired invoice resolved
	// between them and the payer (e.g. "refunded off-chain"). note goes in the
	// event only.
	Settle(_ int, rlm realm, caller address, id uint64, note string)
	Cleanup(_ int, rlm realm, caller address, id uint64)
}

type InvoiceReader interface {
	Quote(id uint64, credit int64) int64
	Render(path string) string
	// InvoiceJSON is one invoice for apps ("null" if not stored)
	// StateJSON is the realm-wide state: version, config, assets, counters.
	InvoiceJSON(id uint64) string
	StateJSON() string
}
