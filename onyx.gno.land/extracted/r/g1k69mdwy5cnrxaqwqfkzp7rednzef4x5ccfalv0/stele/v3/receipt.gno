package stele

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"math"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/attest"
)

const (
	statusAvailable          uint8 = 1
	statusDeleted            uint8 = 2
	statusAccountUnavailable uint8 = 3

	maxOnChainText       = 1024
	maxNormVersionLength = 64
	maxReceiptsPage      = 100
)

// receipts maps a capture key to an avl.Tree of *Receipt keyed by window.
var receipts = avl.NewTree()

// Receipt is one certified receipt of a capture.
type Receipt struct {
	WindowStart  int64
	Status       uint8
	NormVersion  string
	TextHash     [32]byte
	Text         string // Empty when the text is only on IPFS.
	TextOnChain  bool
	Attestations []byte
	Dissents     []Dissent
}

// SubmitReceipt certifies what k to n active witnesses saw for a capture in
// one window. Anyone may submit it: the witness signatures are the authority.
func SubmitReceipt(cur realm, captureID uint64, windowStart int64,
	status uint8, normVersion string, textHash [32]byte, text string,
	attestations []byte) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("receipt submission requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("receipt submission does not accept a payment")
	}
	record := getCapture(captureID)
	validateReceiptFields(status, normVersion, textHash, text)
	if record.LastWindow != 0 {
		if record.Kind == "once" {
			panic("capture is already certified")
		}
		if record.LastStatus == status && record.LastTextHash == textHash && record.LastNormVersion == normVersion {
			panic("receipt does not change the capture state")
		}
	}
	validateReceiptWindow(record, windowStart, time.Now().Unix())

	digest, err := attest.Digest(runtime.ChainID(), cur.PkgPath(), captureID, windowStart, status, normVersion, textHash)
	if err != nil {
		panic(err.Error())
	}
	if !verifyQuorum(digest, attestations) {
		panic("attestations do not reach the witness quorum")
	}
	runtime.AssertOriginCall()

	receipt := &Receipt{
		WindowStart:  windowStart,
		Status:       status,
		NormVersion:  normVersion,
		TextHash:     textHash,
		Text:         text,
		TextOnChain:  text != "",
		Attestations: append([]byte(nil), attestations...),
	}
	captureReceipts(captureID, true).Set(windowKey(windowStart), receipt)
	previous := *record
	record.LastWindow = windowStart
	record.LastStatus = status
	record.LastNormVersion = normVersion
	record.LastTextHash = textHash
	if status == statusAvailable {
		record.LastTextWindow = windowStart
	}

	chain.Emit("ReceiptCertified",
		"id", strconv.FormatUint(captureID, 10),
		"windowStart", strconv.FormatInt(windowStart, 10),
		"status", strconv.Itoa(int(status)),
		"textHash", hex.EncodeToString(textHash[:]),
		"witnesses", attestationKeys(attestations),
	)
	recordChange(&previous, record)
	payFromPot(record)
	payWitnesses(cur, record, attestations)
}

// AddReceiptText stores the text of a certified available receipt that was
// submitted without it. The certified textHash is the authority, so anyone may
// add it. Other statuses have a zero textHash, which no text matches.
func AddReceiptText(cur realm, captureID uint64, windowStart int64, text string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("adding a receipt text requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("adding a receipt text does not accept a payment")
	}
	receipt := getReceipt(captureID, windowStart)
	if receipt.TextOnChain {
		panic("receipt text is already stored on chain")
	}
	if text == "" || len(text) > maxOnChainText || sha256.Sum256([]byte(text)) != receipt.TextHash {
		panic("text must be the whole normalized text of at most 1024 bytes")
	}
	runtime.AssertOriginCall()
	receipt.Text = text
	receipt.TextOnChain = true
}

// Receipts lists the certified receipts of a capture with a window greater
// than afterWindow, in window order, one line per receipt as described in
// docs/CONTRACT.md.
func Receipts(captureID uint64, afterWindow int64, limit int) string {
	getCapture(captureID)
	if limit <= 0 {
		return ""
	}
	if limit > maxReceiptsPage {
		limit = maxReceiptsPage
	}
	tree := captureReceipts(captureID, false)
	if tree == nil {
		return ""
	}
	if afterWindow == math.MaxInt64 {
		return ""
	}
	start := ""
	if afterWindow >= 0 {
		start = windowKey(afterWindow + 1)
	}
	var b strings.Builder
	count := 0
	tree.Iterate(start, "", func(_ string, value any) bool {
		writeReceiptLine(&b, value.(*Receipt))
		count++
		return count >= limit
	})
	return b.String()
}

// ReceiptText returns the text of a certified receipt stored on chain.
func ReceiptText(captureID uint64, windowStart int64) string {
	receipt := getReceipt(captureID, windowStart)
	if !receipt.TextOnChain {
		panic("receipt text is not stored on chain")
	}
	return receipt.Text
}

func validateReceiptFields(status uint8, normVersion string, textHash [32]byte, text string) {
	if status < statusAvailable || status > statusAccountUnavailable {
		panic("invalid receipt status")
	}
	if (status == statusAvailable) == (textHash == [32]byte{}) {
		panic("text hash must be set only for an available text")
	}
	if normVersion == "" || normVersion == "-" || len(normVersion) > maxNormVersionLength || !utf8.ValidString(normVersion) {
		panic("invalid normVersion")
	}
	for _, r := range normVersion {
		if unicode.IsSpace(r) || unicode.IsControl(r) {
			panic("invalid normVersion")
		}
	}
	if text != "" && (status != statusAvailable || len(text) > maxOnChainText || sha256.Sum256([]byte(text)) != textHash) {
		panic("text must be empty or the whole normalized text of at most 1024 bytes")
	}
}

// validateReceiptWindow applies the window rules of docs/CONTRACT.md: the
// window of the block time or the one before it, after the capture opened and
// after its last certified receipt.
func validateReceiptWindow(record *CaptureRecord, windowStart, now int64) {
	if windowStart <= 0 || windowStart%captureWindow != 0 {
		panic("windowStart must be a positive multiple of the capture window")
	}
	if age := now - windowStart; age < 0 || age >= 2*captureWindow {
		panic("windowStart is not the current or previous window")
	}
	if windowStart < record.StartWindow || windowStart <= record.LastWindow {
		panic("windowStart is before the capture or its last receipt")
	}
	if record.Kind == "once" && record.LastWindow == 0 && windowStart >= record.StartWindow+captureDeadline {
		panic("capture expired without a certified receipt")
	}
}

func getCapture(captureID uint64) *CaptureRecord {
	record, ok := captures.Get(captureKey(captureID)).(*CaptureRecord)
	if !ok {
		panic("unknown capture")
	}
	return record
}

func getReceipt(captureID uint64, windowStart int64) *Receipt {
	getCapture(captureID)
	if tree := captureReceipts(captureID, false); tree != nil && windowStart > 0 {
		if receipt, ok := tree.Get(windowKey(windowStart)).(*Receipt); ok {
			return receipt
		}
	}
	panic("unknown receipt")
}

func captureReceipts(captureID uint64, create bool) *avl.Tree {
	key := captureKey(captureID)
	if tree, ok := receipts.Get(key).(*avl.Tree); ok {
		return tree
	}
	if !create {
		return nil
	}
	tree := avl.NewTree()
	receipts.Set(key, tree)
	return tree
}

func writeReceiptLine(b *strings.Builder, r *Receipt) {
	onChain := "0"
	if r.TextOnChain {
		onChain = "1"
	}
	b.WriteString(strings.Join([]string{
		strconv.FormatInt(r.WindowStart, 10),
		strconv.Itoa(int(r.Status)),
		r.NormVersion,
		hex.EncodeToString(r.TextHash[:]),
		onChain,
		hex.EncodeToString(r.Attestations),
	}, " "))
	b.WriteByte('\n')
}

func attestationKeys(attestations []byte) string {
	keys := make([]string, 0, len(attestations)/96)
	for i := 0; i+96 <= len(attestations); i += 96 {
		keys = append(keys, hex.EncodeToString(attestations[i:i+32]))
	}
	return strings.Join(keys, ",")
}

// windowKey orders positive windows: windowStart is always > 0 in the tree.
func windowKey(windowStart int64) string {
	return captureKey(uint64(windowStart))
}
