package webauthn

import (
	"errors"
	"strings"
)

// ClientData holds the security-critical fields parsed from WebAuthn clientDataJSON.
type ClientData struct {
	Type        string
	Challenge   string
	Origin      string
	CrossOrigin bool
}

// ParseClientData parses a WebAuthn clientDataJSON object strictly without external JSON dependencies.
// Rejects malformed JSON, duplicate security keys, nested objects/arrays inside security fields,
// and trailing garbage.
func ParseClientData(raw string) (ClientData, error) {
	p := jsonParser{s: raw}
	p.skipWS()
	if !p.consume('{') {
		return ClientData{}, errors.New("webauthn: clientDataJSON must be a JSON object")
	}
	p.skipWS()
	if p.peek() == '}' {
		return ClientData{}, errors.New("webauthn: empty clientDataJSON")
	}

	var cd ClientData
	var seenType, seenChallenge, seenOrigin, seenCrossOrigin bool

	for {
		p.skipWS()
		key, err := p.parseString()
		if err != nil {
			return ClientData{}, err
		}
		p.skipWS()
		if !p.consume(':') {
			return ClientData{}, errors.New("webauthn: expected ':' in clientDataJSON")
		}
		p.skipWS()

		switch key {
		case "type":
			if seenType {
				return ClientData{}, errors.New("webauthn: duplicate 'type' key in clientDataJSON")
			}
			val, err := p.parseString()
			if err != nil {
				return ClientData{}, err
			}
			cd.Type = val
			seenType = true
		case "challenge":
			if seenChallenge {
				return ClientData{}, errors.New("webauthn: duplicate 'challenge' key in clientDataJSON")
			}
			val, err := p.parseString()
			if err != nil {
				return ClientData{}, err
			}
			cd.Challenge = val
			seenChallenge = true
		case "origin":
			if seenOrigin {
				return ClientData{}, errors.New("webauthn: duplicate 'origin' key in clientDataJSON")
			}
			val, err := p.parseString()
			if err != nil {
				return ClientData{}, err
			}
			cd.Origin = val
			seenOrigin = true
		case "crossOrigin":
			if seenCrossOrigin {
				return ClientData{}, errors.New("webauthn: duplicate 'crossOrigin' key in clientDataJSON")
			}
			b, err := p.parseBool()
			if err != nil {
				return ClientData{}, err
			}
			cd.CrossOrigin = b
			seenCrossOrigin = true
		default:
			// Skip extra browser fields (e.g., "other_keys_can_be_added_here", "topOrigin") safely
			if err := p.skipValue(0); err != nil {
				return ClientData{}, err
			}
		}

		p.skipWS()
		if p.consume(',') {
			continue
		}
		if p.consume('}') {
			break
		}
		return ClientData{}, errors.New("webauthn: expected ',' or '}' in clientDataJSON")
	}

	p.skipWS()
	if p.pos != len(p.s) {
		return ClientData{}, errors.New("webauthn: trailing data after clientDataJSON")
	}
	if !seenType || !seenChallenge || !seenOrigin {
		return ClientData{}, errors.New("webauthn: clientDataJSON missing required type/challenge/origin")
	}
	return cd, nil
}

type jsonParser struct {
	s   string
	pos int
}

func (p *jsonParser) skipWS() {
	for p.pos < len(p.s) {
		switch p.s[p.pos] {
		case ' ', '\t', '\r', '\n':
			p.pos++
		default:
			return
		}
	}
}

func (p *jsonParser) peek() byte {
	if p.pos >= len(p.s) {
		return 0
	}
	return p.s[p.pos]
}

func (p *jsonParser) consume(b byte) bool {
	if p.pos < len(p.s) && p.s[p.pos] == b {
		p.pos++
		return true
	}
	return false
}

func (p *jsonParser) parseString() (string, error) {
	if !p.consume('"') {
		return "", errors.New("webauthn: expected JSON string")
	}
	var sb strings.Builder
	for p.pos < len(p.s) {
		c := p.s[p.pos]
		p.pos++
		if c == '"' {
			return sb.String(), nil
		}
		if c < 0x20 {
			return "", errors.New("webauthn: unescaped control character in JSON string")
		}
		if c == '\\' {
			if p.pos >= len(p.s) {
				return "", errors.New("webauthn: truncated escape in JSON string")
			}
			esc := p.s[p.pos]
			p.pos++
			switch esc {
			case '"', '\\', '/':
				sb.WriteByte(esc)
			case 'b':
				sb.WriteByte('\b')
			case 'f':
				sb.WriteByte('\f')
			case 'n':
				sb.WriteByte('\n')
			case 'r':
				sb.WriteByte('\r')
			case 't':
				sb.WriteByte('\t')
			case 'u':
				if p.pos+4 > len(p.s) {
					return "", errors.New("webauthn: truncated \\u escape in JSON string")
				}
				val, ok := parseHex4(p.s[p.pos : p.pos+4])
				if !ok {
					return "", errors.New("webauthn: invalid \\u escape in JSON string")
				}
				p.pos += 4
				sb.WriteRune(rune(val))
			default:
				return "", errors.New("webauthn: invalid escape in JSON string")
			}
			continue
		}
		sb.WriteByte(c)
	}
	return "", errors.New("webauthn: unterminated JSON string")
}

func parseHex4(s string) (uint32, bool) {
	var v uint32
	for i := 0; i < 4; i++ {
		c := s[i]
		v <<= 4
		switch {
		case c >= '0' && c <= '9':
			v |= uint32(c - '0')
		case c >= 'a' && c <= 'f':
			v |= uint32(c - 'a' + 10)
		case c >= 'A' && c <= 'F':
			v |= uint32(c - 'A' + 10)
		default:
			return 0, false
		}
	}
	return v, true
}

func (p *jsonParser) parseBool() (bool, error) {
	if strings.HasPrefix(p.s[p.pos:], "true") {
		p.pos += 4
		return true, nil
	}
	if strings.HasPrefix(p.s[p.pos:], "false") {
		p.pos += 5
		return false, nil
	}
	return false, errors.New("webauthn: expected boolean in clientDataJSON")
}

func (p *jsonParser) skipValue(depth int) error {
	if depth > 8 {
		return errors.New("webauthn: clientDataJSON nesting too deep")
	}
	p.skipWS()
	c := p.peek()
	switch c {
	case '"':
		_, err := p.parseString()
		return err
	case '{':
		p.pos++
		p.skipWS()
		if p.consume('}') {
			return nil
		}
		for {
			p.skipWS()
			if _, err := p.parseString(); err != nil {
				return err
			}
			p.skipWS()
			if !p.consume(':') {
				return errors.New("webauthn: expected ':' in nested JSON object")
			}
			if err := p.skipValue(depth + 1); err != nil {
				return err
			}
			p.skipWS()
			if p.consume(',') {
				continue
			}
			if p.consume('}') {
				return nil
			}
			return errors.New("webauthn: expected ',' or '}' in nested JSON object")
		}
	case '[':
		p.pos++
		p.skipWS()
		if p.consume(']') {
			return nil
		}
		for {
			if err := p.skipValue(depth + 1); err != nil {
				return err
			}
			p.skipWS()
			if p.consume(',') {
				continue
			}
			if p.consume(']') {
				return nil
			}
			return errors.New("webauthn: expected ',' or ']' in JSON array")
		}
	case 't':
		if strings.HasPrefix(p.s[p.pos:], "true") {
			p.pos += 4
			return nil
		}
		return errors.New("webauthn: invalid JSON token")
	case 'f':
		if strings.HasPrefix(p.s[p.pos:], "false") {
			p.pos += 5
			return nil
		}
		return errors.New("webauthn: invalid JSON token")
	case 'n':
		if strings.HasPrefix(p.s[p.pos:], "null") {
			p.pos += 4
			return nil
		}
		return errors.New("webauthn: invalid JSON token")
	default:
		// JSON number
		start := p.pos
		if p.consume('-') {
			// ok
		}
		if p.pos >= len(p.s) || p.s[p.pos] < '0' || p.s[p.pos] > '9' {
			return errors.New("webauthn: invalid JSON value")
		}
		for p.pos < len(p.s) {
			ch := p.s[p.pos]
			if (ch >= '0' && ch <= '9') || ch == '.' || ch == 'e' || ch == 'E' || ch == '+' || ch == '-' {
				p.pos++
			} else {
				break
			}
		}
		if p.pos == start {
			return errors.New("webauthn: invalid JSON number")
		}
		return nil
	}
}
