// Package registry stores GM1 models on-chain, pinned by SHA-256, and runs
// them for anyone.
//
// Upload is chunked so a model of any allowed size fits the transaction
// limit: Begin declares the name, the byte length and the SHA-256; Append
// adds chunks; Finish recomputes the hash over the stored bytes, checks it
// against the declared one, validates the model with gm.Parse, and freezes
// it under its upload ID (uploads and models share one ID sequence, so model
// IDs can skip numbers). A finished model never changes.
//
// Eval and the read functions are non-crossing: other realms import this
// package and call them directly, and anyone can call them for free with a
// vm/qeval query. The raw model bytes stay on-chain (Raw, Verify), so anyone
// can re-hash them.
package registry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/gm"
)

// Limits.
const (
	// MaxNameLen is the longest model name.
	MaxNameLen = 64
	// MaxOpenUploads is the number of unfinished uploads one address may hold.
	MaxOpenUploads = 2
	// MaxModelsPerUploader bounds the finished models plus open uploads of one address.
	MaxModelsPerUploader = 32
)

// upload is an unfinished model.
type upload struct {
	name     string
	uploader address
	total    int    // declared byte length
	sha      string // declared SHA-256, lowercase hex
	buf      string // bytes received so far
}

// entry is a finished model. The raw bytes live in a separate tree (raws)
// so that evaluating a model does not load them.
type entry struct {
	name     string
	sha      string
	bytes    int
	shape    string
	uploader address
	height   int64
	model    *gm.Model
}

var (
	ids      seqid.ID
	uploads  avl.Tree // upload ID key -> *upload
	models   avl.Tree // model ID key -> *entry
	raws     avl.Tree // model ID key -> raw GM1 bytes
	byHash   avl.Tree // sha256 hex -> model ID (int)
	open     avl.Tree // uploader address -> open upload count (int)
	perOwner avl.Tree // uploader address -> finished model count (int)
)

// key returns the tree key for an ID: fixed width, so keys sort by ID. IDs
// that can never be issued (below 1 or above 10 digits) map to "", which is
// never stored, so lookups report them as unknown.
func key(id int) string {
	if id < 1 || id > 9999999999 {
		return ""
	}
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func count(t *avl.Tree, k string) int {
	v := t.Get(k)
	if v == nil {
		return 0
	}
	return v.(int)
}

// validName reports whether s is a model name: 1..MaxNameLen characters
// from a-z, 0-9, '-', '_' and '.'.
func validName(s string) bool {
	if len(s) == 0 || len(s) > MaxNameLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}

// validSha reports whether s is 64 lowercase hex characters.
func validSha(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// Begin opens an upload and returns its upload ID. The caller becomes the
// uploader; only the uploader may Append, Finish or Cancel it.
//
// name: 1..MaxNameLen characters from a-z, 0-9, '-', '_', '.'.
// totalBytes: the exact GM1 byte length, 7..gm.MaxBytes.
// sha256hex: the SHA-256 of the full GM1 bytes, 64 lowercase hex characters.
//
// Panics: "registry: bad name", "registry: bad size", "registry: bad sha256",
// "registry: model already registered" (a finished model has this hash),
// "registry: too many open uploads" (MaxOpenUploads),
// "registry: too many models" (finished plus open uploads would exceed
// MaxModelsPerUploader).
func Begin(cur realm, name string, totalBytes int, sha256hex string) int {
	caller := cur.Previous().Address()
	if !validName(name) {
		panic("registry: bad name")
	}
	if totalBytes < 7 || totalBytes > gm.MaxBytes {
		panic("registry: bad size")
	}
	if !validSha(sha256hex) {
		panic("registry: bad sha256")
	}
	if byHash.Has(sha256hex) {
		panic("registry: model already registered")
	}
	c := caller.String()
	if count(&open, c) >= MaxOpenUploads {
		panic("registry: too many open uploads")
	}
	if count(&perOwner, c)+count(&open, c) >= MaxModelsPerUploader {
		panic("registry: too many models")
	}
	id := int(ids.Next())
	uploads.Set(key(id), &upload{name: name, uploader: caller, total: totalBytes, sha: sha256hex})
	open.Set(c, count(&open, c)+1)
	chain.Emit("UploadBegin", "upload", strconv.Itoa(id), "name", name, "sha256", sha256hex,
		"bytes", strconv.Itoa(totalBytes), "uploader", c)
	return id
}

// pending returns the upload with this ID after checking that caller owns it.
// Panics: "registry: unknown upload", "registry: not the uploader".
func pending(id int, caller address) *upload {
	v := uploads.Get(key(id))
	if v == nil {
		panic("registry: unknown upload")
	}
	u := v.(*upload)
	if u.uploader != caller {
		panic("registry: not the uploader")
	}
	return u
}

// Append adds chunk to the upload and returns the number of bytes received
// so far. Only the uploader may call it.
//
// Panics: "registry: unknown upload", "registry: not the uploader",
// "registry: empty chunk", "registry: upload exceeds declared size".
func Append(cur realm, uploadID int, chunk []byte) int {
	u := pending(uploadID, cur.Previous().Address())
	if len(chunk) == 0 {
		panic("registry: empty chunk")
	}
	if len(u.buf)+len(chunk) > u.total {
		panic("registry: upload exceeds declared size")
	}
	u.buf += string(chunk)
	return len(u.buf)
}

// Finish completes the upload and returns the model ID, which is the upload ID. Only the
// uploader may call it. It checks, in order: every declared byte arrived;
// the SHA-256 of the received bytes equals the declared hash; no finished
// model has this hash; the bytes parse as a valid GM1 model (gm.Parse). It
// then stores the model, frees the upload and emits "ModelRegistered".
//
// Panics: "registry: unknown upload", "registry: not the uploader",
// "registry: upload incomplete", "registry: hash mismatch",
// "registry: model already registered", and every gm.Parse panic ("gm: ...").
func Finish(cur realm, uploadID int) int {
	caller := cur.Previous().Address()
	u := pending(uploadID, caller)
	if len(u.buf) != u.total {
		panic("registry: upload incomplete")
	}
	if gm.Hash(u.buf) != u.sha {
		panic("registry: hash mismatch")
	}
	if byHash.Has(u.sha) {
		panic("registry: model already registered")
	}
	m := gm.Parse(u.buf)
	id := uploadID
	k := key(id)
	models.Set(k, &entry{name: u.name, sha: u.sha, bytes: u.total, shape: m.Shape(),
		uploader: caller, height: runtime.ChainHeight(), model: m})
	raws.Set(k, u.buf)
	byHash.Set(u.sha, id)
	c := caller.String()
	uploads.Remove(k)
	open.Set(c, count(&open, c)-1)
	perOwner.Set(c, count(&perOwner, c)+1)
	chain.Emit("ModelRegistered", "id", strconv.Itoa(id), "name", u.name, "sha256", u.sha,
		"shape", m.Shape(), "uploader", c)
	return id
}

// Cancel drops an unfinished upload and frees its storage. Only the
// uploader may call it. Panics: "registry: unknown upload",
// "registry: not the uploader".
func Cancel(cur realm, uploadID int) {
	caller := cur.Previous().Address()
	pending(uploadID, caller)
	uploads.Remove(key(uploadID))
	c := caller.String()
	open.Set(c, count(&open, c)-1)
	chain.Emit("UploadCancel", "upload", strconv.Itoa(uploadID))
}

// UploadStatus returns an unfinished upload's received and declared byte
// counts and its uploader, so an interrupted upload can resume. Panics:
// "registry: unknown upload".
func UploadStatus(uploadID int) (received, total int, uploader string) {
	v := uploads.Get(key(uploadID))
	if v == nil {
		panic("registry: unknown upload")
	}
	u := v.(*upload)
	return len(u.buf), u.total, u.uploader.String()
}

// get returns the finished model with this ID. Panics: "registry: unknown model".
func get(id int) *entry {
	v := models.Get(key(id))
	if v == nil {
		panic("registry: unknown model")
	}
	return v.(*entry)
}

// Count returns the number of finished models.
func Count() int { return models.Size() }

// Exists reports whether a finished model has this ID.
func Exists(id int) bool { return models.Has(key(id)) }

// Info returns a finished model's name, SHA-256 (hex), GM1 byte length,
// shape (for example "784-256-10"), uploader address and registration
// height. Panics: "registry: unknown model".
func Info(id int) (name, sha256hex string, bytes int, shape string, uploader string, height int64) {
	e := get(id)
	return e.name, e.sha, e.bytes, e.shape, e.uploader.String(), e.height
}

// Sha256 returns a finished model's SHA-256 (hex). Panics: "registry: unknown model".
func Sha256(id int) string { return get(id).sha }

// InBytes returns the input length, in bytes, that a model's Eval expects.
// Panics: "registry: unknown model".
func InBytes(id int) int { return get(id).model.InBytes() }

// ByHash returns the ID of the finished model with this SHA-256, or 0 when
// there is none. Model IDs start at 1.
func ByHash(sha256hex string) int {
	v := byHash.Get(sha256hex)
	if v == nil {
		return 0
	}
	return v.(int)
}

// Raw returns a finished model's GM1 bytes as lowercase hex, so anyone can
// re-hash them. Panics: "registry: unknown model".
func Raw(id int) string {
	get(id)
	v := raws.Get(key(id))
	return toHex(v.(string))
}

// Verify recomputes the SHA-256 of the stored bytes and reports whether it
// equals the pinned hash. Panics: "registry: unknown model".
func Verify(id int) bool {
	e := get(id)
	v := raws.Get(key(id))
	return gm.Hash(v.(string)) == e.sha
}

// EvalBytes runs model id on input (InBytes(id) bytes, bits LSB-first) and
// returns the scores and the predicted class. Other realms call it directly.
// Panics: "registry: unknown model", "gm: bad input length".
func EvalBytes(id int, input string) ([]int, int) {
	return get(id).model.Eval(input)
}

// EvalHexScores runs model id on a hex input and returns the scores and
// the predicted class. Panics: "registry: unknown model",
// "gm: bad input hex", "gm: bad input length".
func EvalHexScores(id int, inputHex string) ([]int, int) {
	return get(id).model.EvalHex(inputHex)
}

// Eval runs model id on a hex input and returns one line,
// "class=<k> scores=<s0>,<s1>,... model=<sha256>", for vm/qeval.
// Panics: "registry: unknown model", "gm: bad input hex", "gm: bad input length".
func Eval(id int, inputHex string) string {
	e := get(id)
	scores, class := e.model.EvalHex(inputHex)
	return "class=" + strconv.Itoa(class) + " scores=" + JoinInts(scores) + " model=" + e.sha
}

// JoinInts formats xs as comma-separated decimals.
func JoinInts(xs []int) string {
	var b strings.Builder
	for i, x := range xs {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Itoa(x))
	}
	return b.String()
}

func toHex(s string) string {
	const digits = "0123456789abcdef"
	b := make([]byte, 2*len(s))
	for i := 0; i < len(s); i++ {
		b[2*i] = digits[s[i]>>4]
		b[2*i+1] = digits[s[i]&15]
	}
	return string(b)
}

// ---- Render ----

// renderLimit is the number of models the home page lists.
const renderLimit = 50

var (
	router   = mux.NewRouter()
	selfPath string // this realm's package path, for the replay commands in Render
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	router.HandleFunc("", renderHome)
	router.HandleFunc("model/{id}", renderModel)
}

// Render returns the registry home page ("") or one model's page ("model/<id>").
func Render(path string) string { return router.Render(path) }

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# XORealm model registry\n\n")
	b.WriteString("Hash-pinned GM1 models. Every model here runs on-chain for any realm, and every result can be replayed with a free `vm/qeval` query.\n\n")
	b.WriteString("| ID | Name | Shape | Bytes | SHA-256 | Uploader | Height |\n|---|---|---|---|---|---|---|\n")
	// newest first, at most renderLimit rows: the page cost stays bounded
	models.ReverseIterateByOffset(0, renderLimit, func(k string, v any) bool {
		e := v.(*entry)
		id, _ := strconv.Atoi(k)
		b.WriteString("| [" + strconv.Itoa(id) + "](" + strings.TrimPrefix(selfPath, "gno.land") + ":model/" + strconv.Itoa(id) + ") | " + sanitize.TableCell(e.name) +
			" | " + e.shape + " | " + strconv.Itoa(e.bytes) + " | `" + e.sha[:16] + "…` | " +
			e.uploader.String() + " | " + strconv.FormatInt(e.height, 10) + " |\n")
		return false
	})
	b.WriteString("\n" + strconv.Itoa(models.Size()) + " model(s)")
	if models.Size() > renderLimit {
		b.WriteString(", the latest " + strconv.Itoa(renderLimit) + " shown; open any model at `:model/<id>`")
	}
	b.WriteString(".\n\n")
	b.WriteString("Upload your own: `Begin(name, totalBytes, sha256)`, then `Append(uploadID, chunk)` as many times as needed, then `Finish(uploadID)`. Finish checks the hash and validates the model.\n")
	res.Write(b.String())
}

func renderModel(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil || strconv.Itoa(id) != req.GetVar("id") || !Exists(id) {
		res.Write("# Model not found\n")
		return
	}
	e := get(id)
	pkg := selfPath
	var b strings.Builder
	b.WriteString("# Model " + strconv.Itoa(id) + ": " + sanitize.InlineText(e.name) + "\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Shape | " + e.shape + " |\n")
	b.WriteString("| GM1 bytes | " + strconv.Itoa(e.bytes) + " |\n")
	b.WriteString("| SHA-256 | `" + e.sha + "` |\n")
	b.WriteString("| Input | " + strconv.Itoa(e.model.InBits()) + " bits = " + strconv.Itoa(e.model.InBytes()) + " bytes, hex, bits LSB-first |\n")
	b.WriteString("| Uploader | " + e.uploader.String() + " |\n")
	b.WriteString("| Registered at height | " + strconv.FormatInt(e.height, 10) + " |\n\n")
	b.WriteString("## Run it\n\nFree, read-only, from any RPC node:\n\n```\ngnokey query vm/qeval -data '" + pkg + ".Eval(" + strconv.Itoa(id) + ", \"<input hex>\")'\n```\n\n")
	b.WriteString("Check the pin: `" + pkg + ".Verify(" + strconv.Itoa(id) + ")` re-hashes the stored bytes; `Raw(" + strconv.Itoa(id) + ")` returns them as hex.\n")
	res.Write(b.String())
}
