package doppelgopher

import "strconv"

const (
	ModeLang    = "lang"
	ModePersist = "persist"

	VerdictNew      = "new"
	VerdictKnown    = "known"
	VerdictIntended = "intended"

	maxRef        = 64
	maxGoVersion  = 32
	maxBucketID   = 64
	maxBuckets    = 200
	maxBucketsStr = 16000
	maxTitle      = 120
	maxExample    = 4000
)

type entry struct {
	id    string
	count int
}

func validateRun(mode, gnoRef, gnoCommit, goVersion string, cases int, buckets string) []entry {
	if mode != ModeLang && mode != ModePersist {
		panic("mode must be lang or persist")
	}
	if !validToken(gnoRef, maxRef) {
		panic("gnoRef must be 1 to 64 characters of letters, digits and . _ + -")
	}
	if !validCommit(gnoCommit) {
		panic("gnoCommit must be 40 lowercase hex characters")
	}
	if goVersion != "" && !validToken(goVersion, maxGoVersion) {
		panic("goVersion must be at most 32 characters of letters, digits and . _ + -")
	}
	if cases <= 0 {
		panic("cases must be above zero")
	}
	return parseBuckets(buckets, cases)
}

func parseBuckets(s string, cases int) []entry {
	if len(s) > maxBucketsStr {
		panic("buckets string is too long")
	}
	if s == "" {
		return nil
	}
	var out []entry
	start := 0
	for i := 0; i <= len(s); i++ {
		if i < len(s) && s[i] != ';' {
			continue
		}
		e := parseEntry(s[start:i], cases)
		if len(out) > 0 && out[len(out)-1].id >= e.id {
			panic("bucket ids must be unique and sorted")
		}
		if len(out) == maxBuckets {
			panic("too many buckets")
		}
		out = append(out, e)
		start = i + 1
	}
	return out
}

func parseEntry(s string, cases int) entry {
	sep := -1
	for i := 0; i < len(s); i++ {
		if s[i] == ':' {
			sep = i
			break
		}
	}
	if sep < 0 {
		panic("bucket must look like id:count")
	}
	id, num := s[:sep], s[sep+1:]
	if !validKebab(id) {
		panic("bucket id must be kebab-case, 1 to 64 characters")
	}
	if !isDigits(num) || len(num) > 9 {
		panic("bucket count must be a plain number")
	}
	count, _ := strconv.Atoi(num)
	if count < 1 || count > cases {
		panic("bucket count must be between 1 and cases")
	}
	return entry{id: id, count: count}
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func validCommit(s string) bool {
	if len(s) != 40 {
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

// validToken keeps strings safe to place in paths, markdown and SVG.
func validToken(s string, max int) bool {
	if s == "" || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == '.' || c == '_' || c == '+' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

func validKebab(s string) bool {
	if s == "" || len(s) > maxBucketID || s[0] == '-' || s[len(s)-1] == '-' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '-' && s[i-1] == '-' {
			return false
		}
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

// validText allows newlines and tabs only when multiline is set.
func validText(s string, max int, multiline bool) bool {
	if len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\n' || c == '\t' {
			if !multiline {
				return false
			}
			continue
		}
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

func padID(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
