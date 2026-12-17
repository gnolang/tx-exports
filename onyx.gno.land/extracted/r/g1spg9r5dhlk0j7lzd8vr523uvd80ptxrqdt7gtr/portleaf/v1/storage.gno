// Public, versioned bytes in the realm. No external store. A draft is absent
// from the published index, but its transaction inputs are already public.
package portleaf

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const maxFileBytes = 262144
const maxChunkBytes = 12288
const maxFileChunks = 64
const recentFileLimit = 20

type fileVersion struct {
	name, mime, digest       string
	revision, size, received int
	created                  int64
	parts                    [][]byte
}
type fileRecord struct {
	owner    address
	latest   int
	versions map[int]*fileVersion
	draft    *fileVersion
}

// Append IDs once, in first-publication order. A page read touches at most
// two blocks regardless of the owner's history or activity in the global feed.
type ownerCatalog struct {
	count  int
	blocks map[int][]string
}

var fileRecords = make(map[string]*fileRecord)
var recentFiles []string
var ownerCatalogs = make(map[address]*ownerCatalog)

func storageCaller(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach funds")
	}
	return cur.Previous().Address()
}

func storageHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// Begin reserves a random 32-character lowercase hex ID at expected=0.
// To edit, pass the current published revision. No published bytes are changed.
func Begin(cur realm, id string, expected int, name, mime string, size int, digest string) {
	beginFile(storageCaller(cur), id, expected, name, mime, size, digest)
}
func beginFile(who address, id string, expected int, name, mime string, size int, digest string) {
	if !storageHex(id, 32) {
		panic("invalid file ID")
	}
	if !storageHex(digest, 64) {
		panic("invalid digest")
	}
	if size < 1 || size > maxFileBytes {
		panic("invalid file size")
	}
	if len(name) == 0 || len(name) > 128 || !utf8.ValidString(name) || strings.TrimSpace(name) == "" || name == "." || name == ".." {
		panic("invalid file name")
	}
	for _, c := range name {
		if !strconv.IsPrint(c) || c == '/' || c == '\\' {
			panic("invalid file name")
		}
	}
	switch mime {
	case "text/plain", "image/png", "image/jpeg", "image/webp", "image/gif",
		"video/mp4", "video/webm", "application/pdf", "application/octet-stream":
	default:
		panic("unsupported media type")
	}
	f := fileRecords[id]
	if f == nil {
		f = &fileRecord{owner: who, versions: make(map[int]*fileVersion)}
	}
	if f.owner != who {
		panic("not file owner")
	}
	if f.latest != expected {
		panic("stale file revision")
	}
	if f.draft != nil {
		panic("upload already in progress")
	}
	f.draft = &fileVersion{name: name, mime: mime, digest: digest, size: size, revision: expected + 1, created: time.Now().Unix()}
	fileRecords[id] = f
}

func activeUpload(who address, id string, revision int, digest string) *fileRecord {
	f := fileRecords[id]
	if f == nil || f.owner != who {
		panic("not file owner")
	}
	if f.draft == nil || f.draft.revision != revision || f.draft.digest != digest {
		panic("stale upload")
	}
	return f
}

// Append accepts raw bytes. MsgCall decodes its base64 argument in the VM.
// Each zero-based index can be appended exactly once, in order.
func Append(cur realm, id string, revision, index int, data []byte, digest string) {
	appendFile(storageCaller(cur), id, revision, index, data, digest)
}
func appendFile(who address, id string, revision, index int, data []byte, digest string) {
	d := activeUpload(who, id, revision, digest).draft
	if index != len(d.parts) {
		panic("unexpected chunk")
	}
	if len(data) < 1 || len(data) > maxChunkBytes || len(data) > d.size-d.received {
		panic("invalid chunk size")
	}
	if index >= maxFileChunks || d.size-d.received-len(data) > (maxFileChunks-index-1)*maxChunkBytes {
		panic("too many chunks")
	}
	// Do not keep the caller's backing array.
	part := make([]byte, len(data))
	copy(part, data)
	d.parts = append(d.parts, part)
	d.received += len(data)
}

// Publish verifies the entire raw file before switching the current version.
func Publish(cur realm, id string, revision int, digest string) {
	publishFile(storageCaller(cur), id, revision, digest)
}
func publishFile(who address, id string, revision int, digest string) {
	f := activeUpload(who, id, revision, digest)
	d := f.draft
	if d.received != d.size {
		panic("incomplete upload")
	}
	b := make([]byte, 0, d.size)
	for _, part := range d.parts {
		b = append(b, part...)
	}
	sum := sha256.Sum256(b)
	if hex.EncodeToString(sum[:]) != digest {
		panic("digest mismatch")
	}
	d.created = time.Now().Unix()
	f.versions[revision] = d
	f.draft = nil
	if f.latest == 0 {
		c := ownerCatalogs[who]
		if c == nil {
			c = &ownerCatalog{blocks: make(map[int][]string)}
			ownerCatalogs[who] = c
		}
		block := c.count / recentFileLimit
		c.blocks[block] = append(c.blocks[block], id)
		c.count++
	}
	f.latest = revision
	next := []string{id}
	for _, old := range recentFiles {
		if len(next) >= recentFileLimit {
			break
		}
		if old != id {
			next = append(next, old)
		}
	}
	recentFiles = next
}

// Cancel forgets an unpublished draft. It cannot erase public transactions.
func Cancel(cur realm, id string, revision int, digest string) {
	cancelFile(storageCaller(cur), id, revision, digest)
}
func cancelFile(who address, id string, revision int, digest string) {
	f := activeUpload(who, id, revision, digest)
	if f.latest == 0 {
		delete(fileRecords, id)
	} else {
		f.draft = nil
	}
}

func publishedFile(id string, revision int) *fileVersion {
	f := fileRecords[id]
	if f == nil {
		return nil
	}
	if revision == 0 {
		revision = f.latest
	}
	return f.versions[revision]
}
func fileJSON(id string, d *fileVersion) string {
	if d == nil {
		return "null"
	}
	// Only printable UTF-8 names are accepted, so Quote's backslash and
	// quote escapes are JSON-safe. All remaining text fields are restricted.
	return `{"id":"` + id + `","owner":"` + fileRecords[id].owner.String() +
		`","revision":` + strconv.Itoa(d.revision) + `,"name":` + jsonSafe(strconv.Quote(d.name)) +
		`,"mime":"` + d.mime + `","size":` + strconv.Itoa(d.size) + `,"digest":"` + d.digest +
		`","chunks":` + strconv.Itoa(len(d.parts)) + `,"received":` + strconv.Itoa(d.received) +
		`,"created":` + strconv.FormatInt(d.created, 10) + "}"
}

// Manifest returns metadata or JSON null. Revision 0 resolves the latest.
func Manifest(id string, revision int) string {
	return fileJSON(id, publishedFile(id, revision))
}

// Draft returns progress, including received bytes and the next chunk index.
func Draft(id string) string {
	f := fileRecords[id]
	if f == nil {
		return "null"
	}
	return fileJSON(id, f.draft)
}

// Chunk returns one padded base64 slice. Pin a revision for consistent reads.
func Chunk(id string, revision, index int) string {
	d := publishedFile(id, revision)
	if d == nil || index < 0 || index >= len(d.parts) {
		return ""
	}
	return base64.StdEncoding.EncodeToString(d.parts[index])
}

// Files lists the 20 most recently published IDs, newest first.
func Files() string {
	var b strings.Builder
	b.WriteString("[")
	for i, id := range recentFiles {
		if i != 0 {
			b.WriteString(",")
		}
		b.WriteString(Manifest(id, 0))
	}
	b.WriteString("]")
	return b.String()
}

// Revisions update metadata in place without reordering the owner's IDs.
func ownerFiles(owner address, page int) string {
	c := ownerCatalogs[owner]
	// Check bounds before multiplying an untrusted page number.
	if c == nil || c.count == 0 || page < 0 || page > (c.count-1)/recentFileLimit {
		return `{"files":[],"more":false}`
	}
	end := c.count - page*recentFileLimit
	start := end - recentFileLimit
	if start < 0 {
		start = 0
	}
	var b strings.Builder
	b.WriteString(`{"files":[`)
	for i := end - 1; i >= start; i-- {
		if i != end-1 {
			b.WriteString(",")
		}
		id := c.blocks[i/recentFileLimit][i%recentFileLimit]
		b.WriteString(Manifest(id, 0))
	}
	b.WriteString(`],"more":` + strconv.FormatBool(start > 0) + "}")
	return b.String()
}
