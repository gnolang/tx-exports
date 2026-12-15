// MOTIVE registry v1. Published payloads remain untrusted.
package registry

import (
    "chain/runtime"
    "chain/runtime/unsafe"
    "crypto/sha256"
    "encoding/hex"
    "strconv"
)

type Entry struct {
    Publisher address
    Kind string
    ID string
    Version int
    Digest string
    Payload string
    Deprecated bool
    Parent string
}

var entries = make(map[string]Entry)
var latest = make(map[string]int)
var index = make(map[int]string)
var total int
var publisherCount = make(map[string]int)

const maxVersionsPerPublisher = 128
func withinQuota(count int) bool { return count >= 0 && count < maxVersionsPerPublisher }

func base(owner address, kind, id string) string { return string(owner) + ":" + kind + ":" + id }
func key(owner address, kind, id string, version int) string { return base(owner, kind, id) + ":" + strconv.Itoa(version) }
func validID(id string) bool {
    if len(id) < 1 || len(id) > 48 { return false }
    for _, c := range id { if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') { return false } }
    return true
}
func Publish(cur realm, kind, id string, version int, digest, payload string) {
    runtime.AssertOriginCall()
    if len(unsafe.OriginSend()) != 0 { panic("coins not accepted") }
    if (kind != "app" && kind != "recipe") || !validID(id) { panic("invalid identity") }
    if len(payload) < 1 || len(payload) > 8192 { panic("invalid payload size") }
    publish(cur.Previous().Address(), kind, id, version, digest, payload, "")
}

func Fork(cur realm, kind, id, digest, payload string, parent address, parentID string, parentVersion int, parentDigest string) {
    runtime.AssertOriginCall()
    if len(unsafe.OriginSend()) != 0 { panic("coins not accepted") }
    if !validID(parentID) || (kind != "app" && kind != "recipe") { panic("invalid parent") }
    k := key(parent, kind, parentID, parentVersion)
    original, ok := entries[k]
    if !ok || original.Deprecated || original.Digest != parentDigest { panic("invalid parent") }
    publish(cur.Previous().Address(), kind, id, 1, digest, payload, k + ":" + parentDigest)
}

func publish(owner address, kind, id string, version int, digest, payload, parent string) {
    if !validID(id) || len(payload) < 1 || len(payload) > 8192 { panic("invalid publication") }
    if total >= 100000 { panic("registry capacity reached") }
    if !withinQuota(publisherCount[string(owner)]) { panic("publisher quota reached") }
    if version != latest[base(owner, kind, id)]+1 { panic("version must advance by one") }
    if version > 1 { parent = entries[key(owner, kind, id, version-1)].Parent }
    sum := sha256.Sum256([]byte(payload))
    if digest != hex.EncodeToString(sum[:]) { panic("digest mismatch") }
    k := key(owner, kind, id, version)
    entries[k] = Entry{owner, kind, id, version, digest, payload, false, parent}
    latest[base(owner, kind, id)] = version
    index[total] = k
    total++
    publisherCount[string(owner)]++
}
func Deprecate(cur realm, kind, id string, version int) {
    runtime.AssertOriginCall()
    if len(unsafe.OriginSend()) != 0 { panic("coins not accepted") }
    if !validID(id) || (kind != "app" && kind != "recipe") { panic("invalid identity") }
    k := key(cur.Previous().Address(), kind, id, version)
    entry, ok := entries[k]
    if !ok { panic("entry not found") }
    entry.Deprecated = true
    entries[k] = entry
}
func Get(owner address, kind, id string, version int) (Entry, bool) {
    entry, ok := entries[key(owner, kind, id, version)]
    return entry, ok
}
func List(start, limit int) []Entry {
    if start < 0 || limit < 1 || limit > 50 || start > total { panic("invalid range") }
    end := total
    if limit < total-start { end = start + limit }
    result := make([]Entry, 0, end-start)
    for i := start; i < end; i++ { result = append(result, entries[index[i]]) }
    return result
}
func Render(path string) string {
    if path == "" {
        return "# MOTIVE registry\n\nEntries: " + strconv.Itoa(total) + "\n\nPublication does not grant execution authority.\n"
    }
    start, err := strconv.Atoi(path)
    if err != nil { panic("invalid page") }
    result := strconv.Itoa(total)
    for _, entry := range List(start, 5) {
        result += "\n" + key(entry.Publisher, entry.Kind, entry.ID, entry.Version) + "|" + entry.Digest + "|" + strconv.FormatBool(entry.Deprecated) + "|" + entry.Parent + "|" + hex.EncodeToString([]byte(entry.Payload))
    }
    return result
}
