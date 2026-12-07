package coo

import (
	"time"

	storage "gno.land/p/nym-pigeon999/rc0/coo/v0"
)

// Address returns the realm address that holds every campaign's reserve.
func Address() address {
	return self
}

// blockTime is the current block time in unix seconds.
func blockTime() int64 {
	return time.Now().Unix()
}

// pageSize clamps a requested page size to 1..storage.MaxPageSize.
func pageSize(limit int) int {
	if limit <= 0 || limit > storage.MaxPageSize {
		return storage.MaxPageSize
	}

	return limit
}
