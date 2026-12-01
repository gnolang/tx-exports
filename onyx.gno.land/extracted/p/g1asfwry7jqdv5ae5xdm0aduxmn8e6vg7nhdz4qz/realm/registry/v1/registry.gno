// Package registry links versioned attestations to their predecessors.
package registry

import "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/validation/v1"

type Entry struct {
	id       string
	issuer   address
	digest   string
	previous string
	version  uint64
}

func New(id string, issuer address, digest string) (Entry, bool) {
	if !validation.ID(id) || !issuer.IsValid() || !validation.Digest(digest) {
		return Entry{}, false
	}
	return Entry{id: id, issuer: issuer, digest: digest, version: 1}, true
}

func (e Entry) Digest() string {
	return e.digest
}

func (e Entry) Previous() string {
	return e.previous
}

func (e Entry) Version() uint64 {
	return e.version
}

// Append links to the current digest. The consuming realm supplies the
// authenticated issuer and persists the result only if the head is unchanged.
func (e Entry) Append(actor address, expected, next string) (Entry, bool) {
	if e.version == 0 || e.version == ^uint64(0) || actor != e.issuer ||
		expected != e.digest || next == e.digest || !validation.Digest(next) {
		return e, false
	}
	e.previous, e.digest = e.digest, next
	e.version++
	return e, true
}
