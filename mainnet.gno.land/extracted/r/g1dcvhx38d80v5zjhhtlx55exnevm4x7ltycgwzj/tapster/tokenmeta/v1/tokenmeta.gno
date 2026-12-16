// Package tokenmeta stores the profile of a Tapster token that launchpad/v3 has no
// field for: a short description and the SHA-256 of its image (D28).
//
// The image bytes live off chain (Vercel Blob, at tokens/<sha256>.webp); the launchpad
// keeps the URL in ImageURI and this realm pins its hash, so anyone can check the file.
// Storing the image itself on chain would cost ~100 ugnot per byte and bloat state.
//
// Rules:
//   - only the token's creator can set it, once (no edits: what buyers saw stays);
//   - description: valid UTF-8, ≤ 256 code points and ≤ 768 bytes, one line, no
//     [ ] < > ` \ and no links (://, www., t.me, javascript:, data:);
//   - imageSHA256: empty or 64 lowercase hex characters;
//   - display only: nothing here changes a token's score or ✓ label.
package tokenmeta

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	launchpad "gno.land/r/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/launchpad/v3"
)

const (
	launchpadPath  = "gno.land/r/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/launchpad/v3"
	maxDescRunes   = 256
	maxDescBytes   = 768
	maxBoardLimit  = 50
	blobHostSuffix = ".public.blob.vercel-storage.com"
)

// Meta is what a creator recorded for a token.
type Meta struct {
	Symbol      string
	Description string
	ImageSHA256 string
	Creator     address
	SetAt       int64 // unix seconds
	SetHeight   int64
}

var (
	metas    = avl.NewTree() // symbol -> Meta
	selfPath string
)

func init(cur realm) { selfPath = cur.PkgPath() }

func assert(cond bool, msg string) {
	if !cond {
		panic("tapster: " + msg)
	}
}

// SetMeta records the description and image hash of a token. Only its creator can
// call it, and only once. It is meant to be the last message of the launch tx.
func SetMeta(cur realm, symbol, description, imageSHA256 string) {
	assert(launchpad.Exists(symbol), "unknown token "+symbol)
	caller := cur.Previous().Address()
	assert(caller == launchpad.GetInfo(symbol).Creator, "only the token creator can set its profile")
	assert(!metas.Has(symbol), "profile already set for "+symbol)
	assert(validDescription(description), "description must be one line of plain text, at most 256 characters, without links")
	assert(validSHA256(imageSHA256), "imageSHA256 must be empty or 64 lowercase hex characters")
	metas.Set(symbol, Meta{
		Symbol:      symbol,
		Description: description,
		ImageSHA256: imageSHA256,
		Creator:     caller,
		SetAt:       time.Now().Unix(),
		SetHeight:   runtime.ChainHeight(),
	})
	chain.Emit("TokenMeta",
		"symbol", symbol,
		"creator", caller.String(),
		"descLen", strconv.Itoa(len(description)),
		"imageSha256", imageSHA256,
	)
}

// Has reports whether a profile was recorded for a symbol.
func Has(symbol string) bool { return metas.Has(symbol) }

// Get returns the profile of a symbol (zero Meta if none).
func Get(symbol string) Meta {
	v := metas.Get(symbol)
	if v == nil {
		return Meta{}
	}
	return v.(Meta)
}

// Description returns the recorded description ("" if none).
func Description(symbol string) string { return Get(symbol).Description }

// ImageSHA256 returns the recorded image hash ("" if none).
func ImageSHA256(symbol string) string { return Get(symbol).ImageSHA256 }

// validDescription: what the web form also enforces (web/src/lib/tokenmeta.ts).
func validDescription(s string) bool {
	if s == "" {
		return true
	}
	if !utf8.ValidString(s) || len(s) > maxDescBytes || utf8.RuneCountInString(s) > maxDescRunes {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f || strings.ContainsRune("[]<>`\\", r) {
			return false
		}
	}
	l := strings.ToLower(s)
	for _, bad := range []string{"://", "www.", "t.me", "javascript:", "data:"} {
		if strings.Contains(l, bad) {
			return false
		}
	}
	return true
}

func validSHA256(s string) bool {
	if s == "" {
		return true
	}
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// validImageURL: only images the Tapster upload API produced are shown:
// https://<store>.public.blob.vercel-storage.com/tokens/<64 hex>.webp|png
func validImageURL(u string) bool {
	if !strings.HasPrefix(u, "https://") {
		return false
	}
	rest := u[len("https://"):]
	slash := strings.Index(rest, "/")
	if slash <= 0 {
		return false
	}
	host, path := rest[:slash], rest[slash:]
	if !strings.HasSuffix(host, blobHostSuffix) {
		return false
	}
	store := host[:len(host)-len(blobHostSuffix)]
	if store == "" {
		return false
	}
	for i := 0; i < len(store); i++ {
		c := store[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	if !strings.HasPrefix(path, "/tokens/") {
		return false
	}
	file := path[len("/tokens/"):]
	var hash string
	switch {
	case strings.HasSuffix(file, ".webp"):
		hash = file[:len(file)-len(".webp")]
	case strings.HasSuffix(file, ".png"):
		hash = file[:len(file)-len(".png")]
	default:
		return false
	}
	return len(hash) == 64 && validSHA256(hash)
}

// imageFor returns the token's image URL only when it matches the upload pattern and,
// if a hash was recorded, the file name carries that hash.
func imageFor(imageURI, sha string) string {
	if !validImageURL(imageURI) {
		return ""
	}
	if sha != "" && !strings.Contains(imageURI, "/tokens/"+sha+".") {
		return ""
	}
	return imageURI
}

func httpsOnly(u string) string {
	if strings.HasPrefix(u, "https://") {
		return u
	}
	return ""
}

// jsonStr quotes a string for JSON (control characters as \u00XX).
func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20 || r == 0x7f || r == 0x2028 || r == 0x2029:
			h := strconv.FormatInt(int64(r), 16)
			b.WriteString(`\u` + strings.Repeat("0", 4-len(h)) + h)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// Card returns one token as JSON for the web board ("" if the symbol does not exist).
func Card(symbol string) string {
	if !launchpad.Exists(symbol) {
		return ""
	}
	i := launchpad.GetInfo(symbol)
	m := Get(symbol)
	var b strings.Builder
	b.WriteString("{")
	field := func(k, v string, last bool) {
		b.WriteString(jsonStr(k) + ":" + v)
		if !last {
			b.WriteString(",")
		}
	}
	field("symbol", jsonStr(i.Symbol), false)
	field("name", jsonStr(i.Name), false)
	field("image", jsonStr(imageFor(i.ImageURI, m.ImageSHA256)), false)
	field("imageSha256", jsonStr(m.ImageSHA256), false)
	field("description", jsonStr(m.Description), false)
	field("x", jsonStr(httpsOnly(i.Links.X)), false)
	field("telegram", jsonStr(httpsOnly(i.Links.Telegram)), false)
	field("website", jsonStr(httpsOnly(i.Links.Website)), false)
	field("creator", jsonStr(i.Creator.String()), false)
	field("status", jsonStr(i.Status), false)
	field("progressBps", strconv.FormatInt(i.ProgressBps, 10), false)
	field("curve", jsonStr(i.CurveVersion), false)
	field("demo", strconv.FormatBool(i.IsDemo), false)
	field("hasMeta", strconv.FormatBool(metas.Has(symbol)), true)
	b.WriteString("}")
	return b.String()
}

// Board returns tokens newest first as a JSON array; limit is clamped to 1..50.
func Board(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 {
		limit = 1
	}
	if limit > maxBoardLimit {
		limit = maxBoardLimit
	}
	syms := launchpad.Symbols()
	var b strings.Builder
	b.WriteString("[")
	n := 0
	for idx := offset; idx < len(syms) && n < limit; idx++ {
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(Card(syms[idx]))
		n++
	}
	b.WriteString("]")
	return b.String()
}
