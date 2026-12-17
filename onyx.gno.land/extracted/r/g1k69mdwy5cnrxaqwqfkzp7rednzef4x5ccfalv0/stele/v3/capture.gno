package stele

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/binary"
	"encoding/hex"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

const (
	captureWindow       int64 = 300
	captureEscrowDenom        = "ugnot"
	maxCaptureURLLength       = 2048
	maxCapturesPage           = 100
)

var minCapturePrice int64 = 250_000

// captures holds every capture by id. Ids start at 1 and are never removed,
// so the capture with id n is at offset n-1.
var captures = avl.NewTree()

// CaptureRecord is the realm state of one capture.
type CaptureRecord struct {
	ID           uint64
	Kind         string // "once", "page" or "post"
	URL          string
	EveryMinutes int
	StartWindow  int64
	Requester    address
	Escrow       int64  // ugnot held by the realm until the capture is settled.
	ListID       uint64 // The watchlist of a page or post capture, zero for once.

	LastWindow      int64 // Zero before the first certified receipt.
	LastStatus      uint8
	LastNormVersion string
	LastTextHash    [32]byte
	LastTextWindow  int64 // Zero before the first receipt that saw the text.
}

// Capture opens a one-time capture of url. The ugnot sent with the call is
// held in escrow until the capture is settled. Returns the capture id.
func Capture(cur realm, rawURL string) uint64 {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("capture requires a direct wallet call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != captureEscrowDenom || sent[0].Amount < minCapturePrice {
		panic("send at least the minimum capture price in ugnot")
	}
	validateCaptureURL(rawURL)
	runtime.AssertOriginCall()

	id := uint64(captures.Size()) + 1
	record := &CaptureRecord{
		ID:          id,
		Kind:        "once",
		URL:         rawURL,
		StartWindow: nextWindowStart(time.Now().Unix()),
		Requester:   caller.Address(),
		Escrow:      sent[0].Amount,
	}
	captures.Set(captureKey(id), record)
	chain.Emit("CaptureRequested",
		"id", strconv.FormatUint(id, 10),
		"url", rawURL,
		"windowStart", strconv.FormatInt(record.StartWindow, 10),
	)
	return id
}

// Captures lists captures with an id greater than afterID, in id order,
// one line per capture as described in docs/CONTRACT.md.
func Captures(afterID uint64, limit int) string {
	if limit <= 0 {
		return ""
	}
	if limit > maxCapturesPage {
		limit = maxCapturesPage
	}
	if afterID >= uint64(captures.Size()) {
		return ""
	}
	var b strings.Builder
	captures.IterateByOffset(int(afterID), limit, func(_ string, value any) bool {
		writeCaptureLine(&b, value.(*CaptureRecord))
		return false
	})
	return b.String()
}

func writeCaptureLine(b *strings.Builder, c *CaptureRecord) {
	normVersion, textHash := "-", "-"
	if c.LastWindow != 0 {
		normVersion = c.LastNormVersion
		textHash = hex.EncodeToString(c.LastTextHash[:])
	}
	b.WriteString(strconv.FormatUint(c.ID, 10))
	for _, field := range []string{
		c.Kind,
		strconv.Itoa(c.EveryMinutes),
		strconv.FormatInt(c.StartWindow, 10),
		strconv.FormatInt(c.LastWindow, 10),
		strconv.Itoa(int(c.LastStatus)),
		normVersion,
		textHash,
		c.URL,
	} {
		b.WriteByte(' ')
		b.WriteString(field)
	}
	b.WriteByte('\n')
}

// validateCaptureURL accepts an absolute http or https URL with a hostname and no
// whitespace or control characters, so a Captures line always has nine fields.
func validateCaptureURL(rawURL string) {
	if rawURL == "" || len(rawURL) > maxCaptureURLLength || !utf8.ValidString(rawURL) {
		panic("url must be valid UTF-8 and at most 2048 bytes")
	}
	for _, r := range rawURL {
		if unicode.IsSpace(r) || unicode.IsControl(r) {
			panic("url must not contain whitespace or control characters")
		}
	}
	parsed, err := url.Parse(rawURL)
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Hostname() == "" {
		panic("url must be an absolute http or https URL")
	}
}

// nextWindowStart is the first window starting at or after t.
func nextWindowStart(t int64) int64 {
	return (t + captureWindow - 1) / captureWindow * captureWindow
}

func captureKey(id uint64) string {
	return string(binary.BigEndian.AppendUint64(nil, id))
}
