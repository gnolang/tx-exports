package jobmath

import (
	"crypto/sha256"
	"encoding/binary"
	"strconv"
)

// Destination returns the destination index (0 <= index < count) assigned to a
// wallet for one run of a job. Client and realm derive it independently:
//
//  1. s = addr + "|" + job + "|" + epoch + "|" + run
//     (ASCII; numbers in base 10, no padding, no plus sign)
//  2. h = SHA-256(s)
//  3. n = first 8 bytes of h as an UNSIGNED 64-bit big-endian integer
//  4. index = n mod count
func Destination(addr, job string, epoch, run, count int64) int64 {
	if count <= 0 {
		panic("ERR_BAD_ARG: count must be positive")
	}
	h := sha256.Sum256([]byte(DestinationInput(addr, job, epoch, run)))
	n := binary.BigEndian.Uint64(h[:8])
	return int64(n % uint64(count))
}

// DestinationInput returns the exact string that Destination hashes.
func DestinationInput(addr, job string, epoch, run int64) string {
	return addr + "|" + job + "|" + strconv.FormatInt(epoch, 10) + "|" + strconv.FormatInt(run, 10)
}
