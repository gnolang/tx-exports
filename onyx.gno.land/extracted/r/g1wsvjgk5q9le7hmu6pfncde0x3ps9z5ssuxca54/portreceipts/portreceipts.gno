// portreceipts stores an application reference next to a transaction hash.
// Swaps are not routed through this realm.
package portreceipts

import (
	"chain"
	"errors"

	"gno.land/p/nt/avl/v0"
)

type receipt struct {
	signer address
	ref    string
	txHash string
	kind   string
}

var receipts avl.Tree

func Record(cur realm, ref string, txHash string, kind string) {
	if ref == "" || txHash == "" {
		panic(errors.New("ref and hash are required"))
	}
	if receipts.Has(ref) {
		panic(errors.New("receipt already recorded"))
	}
	caller := cur.Previous().Address()
	receipts.Set(ref, &receipt{signer: caller, ref: ref, txHash: txHash, kind: kind})
	chain.Emit("ReceiptRecorded", "ref", ref, "hash", txHash, "kind", kind)
}

func Render(path string) string {
	if path == "" {
		return "# Execution receipts\n\nLook up a reference. This realm does not custody tokens.\n"
	}
	value := receipts.Get(path)
	if value == nil {
		return "Receipt not found.\n"
	}
	item := value.(*receipt)
	return "Reference " + item.ref + "\nKind: " + item.kind + "\nHash: " + item.txHash + "\nSigner: " + item.signer.String() + "\n"
}
