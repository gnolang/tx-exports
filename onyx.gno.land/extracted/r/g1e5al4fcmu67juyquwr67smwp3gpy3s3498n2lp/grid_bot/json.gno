package grid_bot

import (
	"errors"
	"strconv"
	"strings"
)

// parseVaultSnapshot extracts verified top-level fields from a single JSON
// object produced by vaults.GetVaultJSON while ignoring string literal contents
// (preventing injection via vault names).
func parseVaultSnapshot(raw string) (*VaultSnapshot, error) {
	fields, err := parseTopLevelJSONFields(raw)
	if err != nil {
		return nil, err
	}

	leaderStr, ok := fields["leader"]
	if !ok {
		return nil, errors.New("grid_bot: missing vault leader")
	}
	leaderAddr := address(leaderStr)
	if !leaderAddr.IsValid() {
		return nil, errors.New("grid_bot: invalid vault leader address")
	}

	opAddr := address(fields["operator"])
	if !opAddr.IsValid() {
		return nil, errors.New("grid_bot: invalid vault operator address")
	}

	snap := &VaultSnapshot{
		Name:         fields["name"],
		Leader:       leaderAddr,
		Operator:     opAddr,
		OperatorKind: fields["operatorKind"],
		BaseToken:    fields["baseToken"],
		QuoteToken:   fields["quoteToken"],
		Status:       fields["status"],
	}

	if v, err := strconv.ParseUint(fields["id"], 10, 64); err == nil {
		snap.ID = v
	}
	if v, err := strconv.ParseInt(fields["totalNav"], 10, 64); err == nil {
		snap.TotalNav = v
	}
	if v, err := strconv.ParseInt(fields["wugnotBalance"], 10, 64); err == nil {
		snap.WugnotBalance = v
	}
	if v, err := strconv.ParseInt(fields["gnsBalance"], 10, 64); err == nil {
		snap.GnsBalance = v
	}
	if v, err := strconv.ParseInt(fields["maxTradeBps"], 10, 64); err == nil {
		snap.MaxTradeBps = v
	}

	return snap, nil
}

// parseTopLevelJSONFields reads string and scalar number fields at depth 1 of
// a JSON object, skipping nested arrays/objects and handling escaped quotes.
func parseTopLevelJSONFields(s string) (map[string]string, error) {
	n := len(s)
	i := skipWS(s, 0)
	if i >= n || s[i] != '{' {
		return nil, errors.New("grid_bot: expected JSON object")
	}
	i++

	out := make(map[string]string)
	for i < n {
		i = skipWS(s, i)
		if i >= n {
			break
		}
		if s[i] == '}' {
			return out, nil
		}
		if s[i] == ',' {
			i++
			continue
		}
		if s[i] != '"' {
			return nil, errors.New("grid_bot: malformed JSON key")
		}
		key, nextIdx, err := readJSONString(s, i)
		if err != nil {
			return nil, err
		}
		i = skipWS(s, nextIdx)
		if i >= n || s[i] != ':' {
			return nil, errors.New("grid_bot: expected ':' after JSON key")
		}
		i = skipWS(s, i+1)
		if i >= n {
			return nil, errors.New("grid_bot: unexpected EOF in JSON value")
		}

		switch s[i] {
		case '"':
			val, afterVal, err := readJSONString(s, i)
			if err != nil {
				return nil, err
			}
			out[key] = val
			i = afterVal
		case '{', '[':
			afterNested, err := skipNestedJSON(s, i)
			if err != nil {
				return nil, err
			}
			i = afterNested
		default:
			start := i
			for i < n && s[i] != ',' && s[i] != '}' && !isWS(s[i]) {
				i++
			}
			out[key] = s[start:i]
		}
	}
	return nil, errors.New("grid_bot: unterminated JSON object")
}

func readJSONString(s string, start int) (string, int, error) {
	n := len(s)
	if start >= n || s[start] != '"' {
		return "", start, errors.New("grid_bot: expected JSON string")
	}
	var b strings.Builder
	i := start + 1
	for i < n {
		c := s[i]
		if c == '\\' {
			if i+1 >= n {
				return "", i, errors.New("grid_bot: unterminated escape")
			}
			esc := s[i+1]
			switch esc {
			case '"', '\\', '/':
				b.WriteByte(esc)
			case 'n':
				b.WriteByte('\n')
			case 'r':
				b.WriteByte('\r')
			case 't':
				b.WriteByte('\t')
			default:
				b.WriteByte(esc)
			}
			i += 2
			continue
		}
		if c == '"' {
			return b.String(), i + 1, nil
		}
		b.WriteByte(c)
		i++
	}
	return "", start, errors.New("grid_bot: unterminated string")
}

func skipNestedJSON(s string, start int) (int, error) {
	n := len(s)
	depth := 0
	i := start
	for i < n {
		c := s[i]
		if c == '"' {
			_, afterStr, err := readJSONString(s, i)
			if err != nil {
				return i, err
			}
			i = afterStr
			continue
		}
		if c == '{' || c == '[' {
			depth++
		} else if c == '}' || c == ']' {
			depth--
			if depth == 0 {
				return i + 1, nil
			}
		}
		i++
	}
	return start, errors.New("grid_bot: unterminated nested JSON")
}

func skipWS(s string, i int) int {
	for i < len(s) && isWS(s[i]) {
		i++
	}
	return i
}

func isWS(c byte) bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(" ")
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
