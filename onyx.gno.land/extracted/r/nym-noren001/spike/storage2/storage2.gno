// Package storage2 is a Phase 1 measurement for Noren: the storage deposit of
// one B+tree entry per supporter.
package storage2

import "gno.land/p/nt/bptree/v0"

var fans = bptree.NewBPTree32()

// Add stores one supporter record keyed by page and fan.
func Add(cur realm, page, fan, rec string) {
	fans.Set(page+"/"+fan, rec)
}

// Render is required for a realm page.
func Render(_ string) string { return "# storage2 spike" }
