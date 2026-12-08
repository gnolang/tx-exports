package dkim

import "errors"

var (
	ErrMalformedTagList = errors.New("dkim: malformed tag list")
	ErrDuplicateTag     = errors.New("dkim: duplicate tag")
)

// tag is one name=value pair of an RFC 6376 §3.2 tag list. value has
// surrounding whitespace trimmed but internal folding kept. vstart and vend
// locate the untrimmed value in the parsed string: from just after '=' to
// the ';' that ends it (or the end of the string).
type tag struct {
	name   string
	value  string
	vstart int
	vend   int
}

// parseTags parses a DKIM tag list ("a=1; b=2;"). Folding whitespace around
// names, the equals sign and values is ignored. A trailing semicolon is
// allowed. Duplicate tag names are an error.
func parseTags(s string) ([]tag, error) {
	var tags []tag
	seen := map[string]bool{}
	segStart := 0
	eq := -1
	// spec handles the tag-spec [segStart, i).
	spec := func(i int) error {
		if eq < 0 {
			if trimFWS(s[segStart:i]) == "" && i == len(s) && len(tags) > 0 {
				return nil // empty segment after a final ';'
			}
			return ErrMalformedTagList
		}
		name := trimFWS(s[segStart:eq])
		if !isTagName(name) {
			return ErrMalformedTagList
		}
		if seen[name] {
			return ErrDuplicateTag
		}
		seen[name] = true
		tags = append(tags, tag{name: name, value: trimFWS(s[eq+1 : i]), vstart: eq + 1, vend: i})
		return nil
	}
	for i, c := range []byte(s) {
		if c == '=' {
			if eq < 0 {
				eq = i
			}
		} else if c == ';' {
			if err := spec(i); err != nil {
				return nil, err
			}
			segStart = i + 1
			eq = -1
		}
	}
	if err := spec(len(s)); err != nil {
		return nil, err
	}
	return tags, nil
}

// isTagName: ALPHA *ALNUMPUNC (ALNUMPUNC = ALPHA / DIGIT / "_").
func isTagName(s string) bool {
	if len(s) == 0 {
		return false
	}
	for i, c := range []byte(s) {
		alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if i == 0 && !alpha {
			return false
		}
		if !alpha && !(c >= '0' && c <= '9') && c != '_' {
			return false
		}
	}
	return true
}

// trimFWS trims spaces, tabs, CR and LF from both ends.
func trimFWS(s string) string {
	i, j := 0, len(s)
	for i < j && isFWSByte(s[i]) {
		i++
	}
	for j > i && isFWSByte(s[j-1]) {
		j--
	}
	return s[i:j]
}

func isFWSByte(c byte) bool { return c == ' ' || c == '\t' || c == '\r' || c == '\n' }

// listHas reports whether a colon-separated tag value contains item.
func listHas(list, item string) bool {
	start := 0
	for i := 0; i <= len(list); i++ {
		if i < len(list) && list[i] != ':' {
			continue
		}
		if trimFWS(list[start:i]) == item {
			return true
		}
		start = i + 1
	}
	return false
}
