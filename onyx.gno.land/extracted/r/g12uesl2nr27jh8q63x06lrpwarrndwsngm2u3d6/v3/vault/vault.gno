package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Status constants for invoice lifecycle
const (
	StatusIssued   = "ISSUED"
	StatusAccepted = "ACCEPTED"
	StatusPaid     = "PAID"
	StatusVoided   = "VOIDED"
	StatusDisputed = "DISPUTED"
)

// InvoiceRecord represents an on-chain commercial document and settlement agreement.
type InvoiceRecord struct {
	Fingerprint  string // 64 hex characters (SHA-256)
	Submitter    string // Issuer address (freelancer / contractor)
	Recipient    string // Client / Payer address (optional)
	AmountUgnot  int64  // Invoice amount in ugnot (1 GNOT = 1,000,000 ugnot)
	DueDate      int64  // Due date (Unix timestamp)
	DocumentName string // Filename / invoice reference
	Status       string // ISSUED, ACCEPTED, PAID, VOIDED, DISPUTED
	Timestamp    int64  // Issuance timestamp (Unix)
	AcceptedAt   int64  // Client acceptance timestamp (Unix)
	PaidAt       int64  // Settlement timestamp (Unix)
	PaidTx       string // Settlement transaction reference
}

var (
	records      = avl.NewTree() // fingerprint (string) -> *InvoiceRecord
	byIssuer     = avl.NewTree() // issuerAddr (string) -> *avl.Tree (fingerprint -> *InvoiceRecord)
	byRecipient  = avl.NewTree() // recipientAddr (string) -> *avl.Tree (fingerprint -> *InvoiceRecord)
	count        int64
	totalSettled int64 // cumulative ugnot volume settled
)

func indexInvoice(tree *avl.Tree, addr, fp string, rec *InvoiceRecord) {
	if addr == "" {
		return
	}
	var subTree *avl.Tree
	val := tree.Get(addr)
	if val == nil {
		subTree = avl.NewTree()
		tree.Set(addr, subTree)
	} else {
		subTree = val.(*avl.Tree)
	}
	subTree.Set(fp, rec)
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < 64; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	return ufmt.Sprintf("%d.%06d GNOT", whole, frac)
}

func shortPrefix(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "..."
}

func isValidGnoAddr(addr string) bool {
	return len(addr) >= 38 && addr[:2] == "g1"
}

// RegisterInvoice adds a standard invoice fingerprint to the on-chain vault.
// Preserves full backward-compatibility with v1 deployments.
func RegisterInvoice(cur realm, fingerprint, docName string) string {
	return IssueInvoice(cur, fingerprint, docName, "", 0, 0)
}

// IssueInvoice creates an invoice record with designated client and optional payment terms.
func IssueInvoice(cur realm, fingerprint, docName, recipient string, amountUgnot, dueDate int64) string {
	if !isHex64(fingerprint) {
		panic("fingerprint must be exactly 64 hex characters")
	}
	if records.Has(fingerprint) {
		panic("fingerprint already registered")
	}
	if amountUgnot < 0 {
		panic("invoice amount cannot be negative")
	}
	if recipient != "" && !isValidGnoAddr(recipient) {
		panic("recipient must be empty or a valid g1 address")
	}

	addr := cur.Previous().Address().String()
	ts := time.Now().Unix()

	rec := &InvoiceRecord{
		Fingerprint:  fingerprint,
		Submitter:    addr,
		Recipient:    recipient,
		AmountUgnot:  amountUgnot,
		DueDate:      dueDate,
		DocumentName: docName,
		Status:       StatusIssued,
		Timestamp:    ts,
	}

	records.Set(fingerprint, rec)
	indexInvoice(byIssuer, addr, fingerprint, rec)
	if recipient != "" {
		indexInvoice(byRecipient, recipient, fingerprint, rec)
	}
	count++

	chain.Emit(
		"InvoiceIssued",
		"fingerprint", fingerprint,
		"issuer", addr,
		"recipient", recipient,
		"amount", ufmt.Sprintf("%d", amountUgnot),
		"doc", docName,
	)
	return ufmt.Sprintf("SUCCESS: registered %s", fingerprint)
}

// AcceptInvoice allows the designated client/recipient to cryptographically sign acceptance on-chain.
func AcceptInvoice(cur realm, fingerprint string) string {
	val := records.Get(fingerprint)
	if val == nil {
		panic("invoice not found")
	}
	rec := val.(*InvoiceRecord)

	caller := cur.Previous().Address().String()
	if rec.Recipient == "" {
		panic("public proof records without a designated recipient cannot be accepted")
	}
	if caller != rec.Recipient {
		panic("only the designated client/recipient can accept this invoice")
	}
	if rec.Status != StatusIssued {
		panic(ufmt.Sprintf("cannot accept invoice in status: %s", rec.Status))
	}

	rec.Status = StatusAccepted
	rec.AcceptedAt = time.Now().Unix()

	chain.Emit("InvoiceAccepted", "fingerprint", fingerprint, "recipient", caller)
	return ufmt.Sprintf("SUCCESS: accepted %s", fingerprint)
}

// PayInvoice settles an accepted invoice on-chain by transferring ugnot to the issuer
// and refunding any overpayment back to the payer.
func PayInvoice(cur realm, fingerprint string) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	val := records.Get(fingerprint)
	if val == nil {
		panic("invoice not found")
	}
	rec := val.(*InvoiceRecord)

	callerAddr := cur.Previous().Address()
	caller := callerAddr.String()
	if rec.Recipient == "" {
		panic("public proof records without a designated recipient cannot be paid")
	}
	if caller != rec.Recipient {
		panic("only designated recipient can pay this invoice")
	}
	if rec.Status != StatusAccepted {
		panic(ufmt.Sprintf("invoice must be ACCEPTED before payment (current: %s)", rec.Status))
	}

	sent := unsafe.OriginSend()
	ugnotSent := sent.AmountOf("ugnot")
	if ugnotSent < rec.AmountUgnot {
		panic(ufmt.Sprintf("insufficient ugnot sent: got %d, need %d", ugnotSent, rec.AmountUgnot))
	}

	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	if rec.AmountUgnot > 0 {
		b.SendCoins(realmAddr, address(rec.Submitter), chain.NewCoins(chain.NewCoin("ugnot", rec.AmountUgnot)))
	}
	if ugnotSent > rec.AmountUgnot {
		refund := ugnotSent - rec.AmountUgnot
		b.SendCoins(realmAddr, callerAddr, chain.NewCoins(chain.NewCoin("ugnot", refund)))
	}

	rec.Status = StatusPaid
	rec.PaidAt = time.Now().Unix()
	totalSettled += rec.AmountUgnot

	chain.Emit(
		"InvoicePaid",
		"fingerprint", fingerprint,
		"payer", caller,
		"amount", ufmt.Sprintf("%d", rec.AmountUgnot),
	)
	return ufmt.Sprintf("SUCCESS: paid %s", fingerprint)
}

// VoidInvoice allows the issuer to cancel an invoice only while it is still ISSUED.
func VoidInvoice(cur realm, fingerprint, reason string) string {
	val := records.Get(fingerprint)
	if val == nil {
		panic("invoice not found")
	}
	rec := val.(*InvoiceRecord)

	caller := cur.Previous().Address().String()
	if caller != rec.Submitter {
		panic("only the invoice issuer can void this invoice")
	}
	if rec.Status != StatusIssued {
		panic(ufmt.Sprintf("can only void ISSUED invoices (current: %s)", rec.Status))
	}

	rec.Status = StatusVoided
	chain.Emit("InvoiceVoided", "fingerprint", fingerprint, "reason", reason)
	return ufmt.Sprintf("SUCCESS: voided %s", fingerprint)
}

// DisputeInvoice flags an invoice as disputed by either party for arbitration (not allowed after PAID or VOIDED).
func DisputeInvoice(cur realm, fingerprint, reason string) string {
	val := records.Get(fingerprint)
	if val == nil {
		panic("invoice not found")
	}
	rec := val.(*InvoiceRecord)

	caller := cur.Previous().Address().String()
	if caller != rec.Submitter && caller != rec.Recipient {
		panic("only the issuer or recipient can dispute this invoice")
	}
	if rec.Status == StatusPaid || rec.Status == StatusVoided {
		panic(ufmt.Sprintf("cannot dispute invoice in status: %s", rec.Status))
	}

	rec.Status = StatusDisputed
	chain.Emit("InvoiceDisputed", "fingerprint", fingerprint, "disputer", caller, "reason", reason)
	return ufmt.Sprintf("SUCCESS: disputed %s", fingerprint)
}

// GetRecord returns pipe-delimited record info for fast RPC extraction.
func GetRecord(fingerprint string) string {
	val := records.Get(fingerprint)
	if val == nil {
		return ""
	}
	r := val.(*InvoiceRecord)
	return ufmt.Sprintf(
		"%s|%s|%d|%s|%s|%s|%d|%d|%d|%d",
		r.Fingerprint, r.Submitter, r.Timestamp, r.DocumentName,
		r.Status, r.Recipient, r.AmountUgnot, r.DueDate, r.AcceptedAt, r.PaidAt,
	)
}

// HasRecord checks if fingerprint exists.
func HasRecord(fingerprint string) bool {
	return records.Has(fingerprint)
}

// GetCount returns total registered fingerprints.
func GetCount() int64 {
	return count
}

// GetTotalSettled returns cumulative ugnot volume settled.
func GetTotalSettled() int64 {
	return totalSettled
}

// GetUserInvoiceCount returns the number of invoices issued or received by address.
func GetUserInvoiceCount(addr string, asIssuer bool) int {
	tree := byIssuer
	if !asIssuer {
		tree = byRecipient
	}
	val := tree.Get(addr)
	if val == nil {
		return 0
	}
	return val.(*avl.Tree).Size()
}

// Render returns markdown view of the vault, user portfolio, or individual verification receipt.
func Render(path string) string {
	if path == "" {
		md := "# Invoice Fingerprint Vault & Settlement Protocol\n\n"
		md += "> Sovereign proof-of-existence, bilateral agreement verification, and settlement protocol on Gno.land.\n\n"
		md += "### 📊 Protocol Metrics\n"
		md += ufmt.Sprintf("- **Total Registered Invoices:** `%d`\n", count)
		md += ufmt.Sprintf("- **Total Volume Settled:** `%s`\n", formatGnot(totalSettled))
		md += "\n---\n\n"
		md += "### 🔍 Explorer & Verification Paths\n"
		md += "- **Verify Fingerprint:** Append `/verify/<64-char-hex-hash>` to verify any document's cryptographic integrity.\n"
		md += "- **User Portfolio:** Append `/u/<gno_address>` to view all invoices issued or received by a wallet.\n"
		md += "- **Protocol Stats:** Append `/stats` for state telemetry.\n"
		return md
	}

	if path == "stats" {
		md := "# Invoice Vault Protocol Telemetry\n\n"
		md += ufmt.Sprintf("- **Registered Documents:** `%d`\n", count)
		md += ufmt.Sprintf("- **Total Volume Settled:** `%s`\n", formatGnot(totalSettled))
		md += "- **Protocol State:** Active (Deterministic AVL Tree)\n"
		md += "- **Chain ID:** `onyx-1`\n"
		return md
	}

	prefixU := "u/"
	if len(path) > len(prefixU) && path[:len(prefixU)] == prefixU {
		targetAddr := path[len(prefixU):]
		md := ufmt.Sprintf("# Commercial Portfolio for `%s`\n\n", targetAddr)

		issuedTreeVal := byIssuer.Get(targetAddr)
		if issuedTreeVal == nil || issuedTreeVal.(*avl.Tree).Size() == 0 {
			md += "### Issued Invoices\n*No invoices issued by this address yet.*\n\n"
		} else {
			md += "### Issued Invoices\n\n"
			md += "| Document | Fingerprint | Client | Amount | Status | Issued Date |\n"
			md += "| :--- | :--- | :--- | :--- | :--- | :--- |\n"
			issuedTree := issuedTreeVal.(*avl.Tree)
			issuedTree.Iterate("", "", func(key string, val interface{}) bool {
				r := val.(*InvoiceRecord)
				clientStr := "Public"
				if r.Recipient != "" {
					clientStr = ufmt.Sprintf("`%s`", shortPrefix(r.Recipient, 8))
				}
				md += ufmt.Sprintf(
					"| %s | `%s` | %s | %s | **%s** | %d |\n",
					r.DocumentName, shortPrefix(r.Fingerprint, 12), clientStr, formatGnot(r.AmountUgnot), r.Status, r.Timestamp,
				)
				return false
			})
			md += "\n"
		}

		recvTreeVal := byRecipient.Get(targetAddr)
		if recvTreeVal != nil && recvTreeVal.(*avl.Tree).Size() > 0 {
			md += "### Invoices Received (Pending / Paid)\n\n"
			md += "| Document | Fingerprint | Issuer | Amount | Status | Issued Date |\n"
			md += "| :--- | :--- | :--- | :--- | :--- | :--- |\n"
			recvTree := recvTreeVal.(*avl.Tree)
			recvTree.Iterate("", "", func(key string, val interface{}) bool {
				r := val.(*InvoiceRecord)
				md += ufmt.Sprintf(
					"| %s | `%s` | `%s` | %s | **%s** | %d |\n",
					r.DocumentName, shortPrefix(r.Fingerprint, 12), shortPrefix(r.Submitter, 8), formatGnot(r.AmountUgnot), r.Status, r.Timestamp,
				)
				return false
			})
			md += "\n"
		}

		return md
	}

	prefixV := "verify/"
	hash := path
	if len(path) > len(prefixV) && path[:len(prefixV)] == prefixV {
		hash = path[len(prefixV):]
	}

	if records.Has(hash) {
		val := records.Get(hash)
		r := val.(*InvoiceRecord)
		md := "# Cryptographic Proof Certificate\n\n"
		md += "```\n"
		md += "====================================================================\n"
		md += "                 GNO.LAND PROOF-OF-EXISTENCE SEAL                    \n"
		md += "                      STATUS: VALID ON-CHAIN                        \n"
		md += "====================================================================\n"
		md += "```\n\n"
		md += ufmt.Sprintf("- **Document Name:** `%s`\n", r.DocumentName)
		md += ufmt.Sprintf("- **SHA-256 Fingerprint:** `%s`\n", r.Fingerprint)
		md += ufmt.Sprintf("- **Issuer Address:** `%s`\n", r.Submitter)
		if r.Recipient != "" {
			md += ufmt.Sprintf("- **Designated Client:** `%s`\n", r.Recipient)
		}
		if r.AmountUgnot > 0 {
			md += ufmt.Sprintf("- **Settlement Amount:** `%s`\n", formatGnot(r.AmountUgnot))
		}
		md += ufmt.Sprintf("- **Lifecycle Status:** **%s**\n", r.Status)
		md += ufmt.Sprintf("- **Issued Timestamp:** `%d`\n", r.Timestamp)
		if r.AcceptedAt > 0 {
			md += ufmt.Sprintf("- **Client Accepted At:** `%d`\n", r.AcceptedAt)
		}
		if r.PaidAt > 0 {
			md += ufmt.Sprintf("- **Settled On-Chain At:** `%d`\n", r.PaidAt)
		}
		md += "- **Consensus Network:** Gno.land Testnet (`onyx-1`)\n"
		md += "- **Integrity Verification:** VALID ON-CHAIN\n"
		return md
	}

	return ufmt.Sprintf("# Not Found\n\nFingerprint `%s` was NOT found in this vault.", hash)
}
