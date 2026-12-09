package hub

import (
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
)

// Per-fan records are packed into small buckets (DECISIONS.md, ADR-9). A
// bucket holds one line per fan, "<address>|<field>|<field>...". A new fan
// usually adds one short line instead of a whole tree entry: about 62 bytes of
// storage deposit instead of 461 (B+tree entry) or 2,090 (AVL entry),
// measured on onyx.
//
// Buckets are capped at BucketCap lines, so no read or rewrite ever touches
// more than one bounded string per level (ADR-13). A fan's record lives on the
// first level, along the path spelled by its address, whose bucket had room
// when the record was created:
//
//	level 0: <prefix>                 (shared by the first BucketCap records)
//	level 1: <prefix><a[2]>           (the character after "g1")
//	level 2: <prefix><a[2]><a[3]>
//	...
//
// Someone who fills the buckets on a victim's path only pushes new records one
// level deeper; every lookup stays bounded by BucketCap lines per level.
// Emptied buckets are kept (as empty strings), so the levels below them stay
// reachable.
//
// Prefixes:
//
//	s/<page>/            supporters of a page: fan|count|totalUgnot|firstHeight
//	f/<fan>/             pages a fan supports (seals): page|firstHeight
//	q/<page>/<goal>/     pledges to one goal: fan|heldUgnot
//	r/<page>/            reactions: fan|kindBits
//	u/<page>/<link>/     paid-link unlocks: fan|height
var buckets = bptree.NewBPTree32()

// BucketCap is the most lines one bucket holds.
const BucketCap = 64

// maxLevels bounds the path: a g1 address has 38 characters after "g1".
const maxLevels = 38

func levelKey(prefix, id string, level int) string {
	if level == 0 {
		return prefix
	}
	if len(id) < 2+level {
		return prefix + "_" + strconv.Itoa(level)
	}
	return prefix + id[2:2+level]
}

func lineCount(bucket string) int {
	if bucket == "" {
		return 0
	}
	return strings.Count(bucket, "\n") + 1
}

// findLine returns the fields after the id of the line whose first field is
// id, and whether it exists.
func findLine(bucket, id string) ([]string, bool) {
	for _, line := range strings.Split(bucket, "\n") {
		if strings.HasPrefix(line, id+"|") {
			return strings.Split(line, "|")[1:], true
		}
	}
	return nil, false
}

// putLine replaces the line for id, or appends it, and returns the new bucket.
func putLine(bucket, id string, fields []string) string {
	line := id + "|" + strings.Join(fields, "|")
	if bucket == "" {
		return line
	}
	lines := strings.Split(bucket, "\n")
	for i, l := range lines {
		if strings.HasPrefix(l, id+"|") {
			lines[i] = line
			return strings.Join(lines, "\n")
		}
	}
	return bucket + "\n" + line
}

// dropLine removes the line for id and returns the new bucket.
func dropLine(bucket, id string) string {
	kept := []string{}
	for _, l := range strings.Split(bucket, "\n") {
		if l != "" && !strings.HasPrefix(l, id+"|") {
			kept = append(kept, l)
		}
	}
	return strings.Join(kept, "\n")
}

// locate returns the bucket key holding id's record, or "" when there is none.
func locate(prefix, id string) string {
	for level := 0; level <= maxLevels; level++ {
		key := levelKey(prefix, id, level)
		v := buckets.Get(key)
		if v == nil {
			return ""
		}
		if _, ok := findLine(v.(string), id); ok {
			return key
		}
	}
	return ""
}

// getRecord returns id's fields under prefix.
func getRecord(prefix, id string) ([]string, bool) {
	key := locate(prefix, id)
	if key == "" {
		return nil, false
	}
	return findLine(buckets.Get(key).(string), id)
}

// setRecord updates id's record in place, or creates it on the first level
// along id's path whose bucket has room.
func setRecord(prefix, id string, fields []string) {
	if key := locate(prefix, id); key != "" {
		buckets.Set(key, putLine(buckets.Get(key).(string), id, fields))
		return
	}
	for level := 0; level <= maxLevels; level++ {
		key := levelKey(prefix, id, level)
		bucket := ""
		if v := buckets.Get(key); v != nil {
			bucket = v.(string)
		}
		if lineCount(bucket) < BucketCap {
			buckets.Set(key, putLine(bucket, id, fields))
			return
		}
	}
	panic("noren hub: no room for this record")
}

// deleteRecord removes id's record. The bucket stays, possibly empty, so the
// levels below it remain reachable.
func deleteRecord(prefix, id string) {
	if key := locate(prefix, id); key != "" {
		buckets.Set(key, dropLine(buckets.Get(key).(string), id))
	}
}

func atoi64(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic("noren hub: corrupt record")
	}
	return n
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }
