package workrules

import "strings"

const MaxAmount int64 = 1000000000000

func ValidAllocation(amount, bps int64) bool {
	return amount >= 0 && amount <= MaxAmount && bps >= 0 && bps <= 10000
}

func Share(amount, bps int64) int64 {
	if !ValidAllocation(amount, bps) {
		panic("invalid allocation")
	}
	return amount * bps / 10000
}
func Repository(s string) bool {
	parts := strings.Split(s, "/")
	if len(parts) != 2 || len(s) > 140 {
		return false
	}
	for _, part := range parts {
		if part == "" || part == "." || part == ".." {
			return false
		}
		for _, c := range part {
			if (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') && (c < '0' || c > '9') && c != '-' && c != '_' && c != '.' {
				return false
			}
		}
	}
	return true
}
func Commit(s string) bool {
	if len(s) != 40 {
		return false
	}
	for _, c := range s {
		if (c < 'a' || c > 'f') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}
