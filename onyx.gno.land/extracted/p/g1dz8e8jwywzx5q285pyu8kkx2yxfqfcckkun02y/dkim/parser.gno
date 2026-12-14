// Package dkim implements RFC 6376 DomainKeys Identified Mail (DKIM) parsing,
// simple/relaxed header & body canonicalization, and RSA-SHA256 / Ed25519-SHA256
// verification on Gno.land v1.8.1.
package dkim

import (
	"encoding/base64"
	"errors"
	"strconv"
	"strings"
)

// Header represents a single raw RFC 5322 email header (preserving folded lines for simple/relaxed canon).
type Header struct {
	Name     string // Original case header name (before ':')
	Lower    string // Lowercased header name
	RawValue string // Exact bytes after ':' (including leading WSP and any folded CRLF+WSP lines)
	RawLine  string // Exact original "Name:RawValue" (with \r\n line breaks inside folded lines, no trailing CRLF)
}

// Signature represents a parsed RFC 6376 DKIM-Signature header value.
type Signature struct {
	Version     string
	Algorithm   string // "rsa-sha256" or "ed25519-sha256"
	HeaderCanon string // "simple" or "relaxed"
	BodyCanon   string // "simple" or "relaxed"
	Domain      string // d=
	Selector    string // s=
	Headers     []string
	BodyHash    []byte // decoded bh=
	SigBytes    []byte // decoded b=
	Timestamp   int64  // optional t=
	Expiration  int64  // optional x=
	HasBodyLen  bool   // l= present (rejected by default to prevent body-append spoofing)
}

// SplitEmail separates a raw RFC 5322 .eml message into its ordered header list and body.
// Normalizes bare LF line endings to CRLF per RFC 6376 interoperability practice.
func SplitEmail(rawEML string) ([]Header, string, error) {
	if rawEML == "" {
		return nil, "", errors.New("dkim: empty email")
	}
	norm := normalizeCRLF(rawEML)

	// Locate header/body separator "\r\n\r\n"
	var headerBlock, body string
	if idx := strings.Index(norm, "\r\n\r\n"); idx >= 0 {
		headerBlock = norm[:idx]
		body = norm[idx+4:]
	} else if strings.HasPrefix(norm, "\r\n") {
		return nil, "", errors.New("dkim: email has no headers")
	} else {
		headerBlock = norm
		body = ""
	}

	lines := strings.Split(headerBlock, "\r\n")
	var headers []Header
	for _, line := range lines {
		if line == "" {
			continue
		}
		// Folded continuation line starts with SP or HTAB
		if line[0] == ' ' || line[0] == '\t' {
			if len(headers) == 0 {
				return nil, "", errors.New("dkim: leading folded continuation line without header")
			}
			last := &headers[len(headers)-1]
			last.RawValue += "\r\n" + line
			last.RawLine += "\r\n" + line
			continue
		}
		colon := strings.IndexByte(line, ':')
		if colon <= 0 {
			return nil, "", errors.New("dkim: malformed header line missing ':'")
		}
		name := line[:colon]
		val := line[colon+1:]
		headers = append(headers, Header{
			Name:     name,
			Lower:    strings.ToLower(strings.TrimSpace(name)),
			RawValue: val,
			RawLine:  line,
		})
	}
	if len(headers) == 0 {
		return nil, "", errors.New("dkim: no headers found")
	}
	return headers, body, nil
}

// ParseDKIMSignature parses a DKIM-Signature header value into a validated Signature struct.
func ParseDKIMSignature(rawValue string) (Signature, error) {
	sig := Signature{
		HeaderCanon: "simple",
		BodyCanon:   "simple",
	}

	parts := strings.Split(rawValue, ";")
	seen := make(map[string]bool)
	for _, part := range parts {
		part = trimAllWSP(part)
		if part == "" {
			continue
		}
		eq := strings.IndexByte(part, '=')
		if eq <= 0 {
			return Signature{}, errors.New("dkim: malformed tag in DKIM-Signature")
		}
		tag := trimAllWSP(part[:eq])
		val := trimAllWSP(part[eq+1:])
		if seen[tag] {
			return Signature{}, errors.New("dkim: duplicate tag '" + tag + "' in DKIM-Signature")
		}
		seen[tag] = true

		switch tag {
		case "v":
			sig.Version = val
		case "a":
			sig.Algorithm = strings.ToLower(val)
		case "c":
			c := strings.ToLower(val)
			if slash := strings.IndexByte(c, '/'); slash >= 0 {
				sig.HeaderCanon = c[:slash]
				sig.BodyCanon = c[slash+1:]
			} else {
				sig.HeaderCanon = c
				sig.BodyCanon = "simple"
			}
		case "d":
			sig.Domain = strings.ToLower(val)
		case "s":
			sig.Selector = val
		case "h":
			rawHs := strings.Split(val, ":")
			for _, h := range rawHs {
				hn := strings.ToLower(stripWSP(h))
				if hn != "" {
					sig.Headers = append(sig.Headers, hn)
				}
			}
		case "bh":
			b, err := base64.StdEncoding.DecodeString(stripWSP(val))
			if err != nil || len(b) != 32 {
				return Signature{}, errors.New("dkim: invalid bh= base64 SHA-256 body hash")
			}
			sig.BodyHash = b
		case "b":
			b, err := base64.StdEncoding.DecodeString(stripWSP(val))
			if err != nil || len(b) == 0 {
				return Signature{}, errors.New("dkim: invalid b= base64 signature")
			}
			sig.SigBytes = b
		case "t":
			v, err := strconv.ParseInt(stripWSP(val), 10, 64)
			if err != nil || v < 0 {
				return Signature{}, errors.New("dkim: invalid t= timestamp")
			}
			sig.Timestamp = v
		case "x":
			v, err := strconv.ParseInt(stripWSP(val), 10, 64)
			if err != nil || v < 0 {
				return Signature{}, errors.New("dkim: invalid x= expiration")
			}
			sig.Expiration = v
		case "l":
			sig.HasBodyLen = true
		}
	}

	if sig.Version != "1" {
		return Signature{}, errors.New("dkim: unsupported DKIM version (must be v=1)")
	}
	if sig.Algorithm != "rsa-sha256" && sig.Algorithm != "ed25519-sha256" {
		return Signature{}, errors.New("dkim: unsupported algorithm (must be rsa-sha256 or ed25519-sha256)")
	}
	if (sig.HeaderCanon != "simple" && sig.HeaderCanon != "relaxed") ||
		(sig.BodyCanon != "simple" && sig.BodyCanon != "relaxed") {
		return Signature{}, errors.New("dkim: unsupported canonicalization mode")
	}
	if sig.Domain == "" || sig.Selector == "" {
		return Signature{}, errors.New("dkim: missing required d= or s= tag")
	}
	if len(sig.Headers) == 0 {
		return Signature{}, errors.New("dkim: missing required h= signed headers list")
	}
	if len(sig.BodyHash) != 32 || len(sig.SigBytes) == 0 {
		return Signature{}, errors.New("dkim: missing required bh= or b= tag")
	}
	if sig.HasBodyLen {
		return Signature{}, errors.New("dkim: l= body-length tag rejected for security")
	}
	if sig.Expiration > 0 && sig.Timestamp > 0 && sig.Expiration <= sig.Timestamp {
		return Signature{}, errors.New("dkim: invalid expiration x <= t")
	}

	// RFC 6376 §5.4: "from" MUST be signed
	hasFrom := false
	for _, h := range sig.Headers {
		if h == "from" {
			hasFrom = true
			break
		}
	}
	if !hasFrom {
		return Signature{}, errors.New("dkim: 'from' header must be included in h=")
	}
	return sig, nil
}

func normalizeCRLF(s string) string {
	var sb strings.Builder
	sb.Grow(len(s) + 32)
	for i := 0; i < len(s); i++ {
		if s[i] == '\r' {
			if i+1 < len(s) && s[i+1] == '\n' {
				sb.WriteString("\r\n")
				i++
			} else {
				sb.WriteString("\r\n")
			}
		} else if s[i] == '\n' {
			sb.WriteString("\r\n")
		} else {
			sb.WriteByte(s[i])
		}
	}
	return sb.String()
}

func trimAllWSP(s string) string {
	return strings.Trim(s, " \t\r\n")
}

func stripWSP(s string) string {
	var sb strings.Builder
	sb.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c != ' ' && c != '\t' && c != '\r' && c != '\n' {
			sb.WriteByte(c)
		}
	}
	return sb.String()
}
