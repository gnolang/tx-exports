package evidence

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// NormalizeEnvelope trims outer whitespace on all textual fields identically for both
// pure package callers and realm entrypoints so canonical bytes always match byte-for-byte.
func NormalizeEnvelope(env Envelope) Envelope {
	out := Envelope{
		Version:       env.Version,
		CaseSlug:      strings.TrimSpace(env.CaseSlug),
		ProtocolSlug:  strings.TrimSpace(env.ProtocolSlug),
		Claim:         strings.TrimSpace(env.Claim),
		Verdict:       strings.TrimSpace(env.Verdict),
		ConfidenceBps: env.ConfidenceBps,
		IssuedAt:      strings.TrimSpace(env.IssuedAt),
	}
	if len(env.Sources) > 0 {
		out.Sources = make([]Source, len(env.Sources))
		for i, src := range env.Sources {
			out.Sources[i] = Source{
				Title: strings.TrimSpace(src.Title),
				URL:   strings.TrimSpace(src.URL),
			}
		}
	}
	return out
}

const sourcesFramedPrefix = "aegis-sources-v1|"

// EncodeSourcesSpec encodes 1..8 Sources into an unambiguous, lossless length-prefixed string:
//   "aegis-sources-v1|<count>|<titleLen>:<title><urlLen>:<url>..."
// Preserves arbitrary valid UTF-8 titles including embedded tabs and newlines so pure-package
// envelopes and realm multi-source entrypoints match byte-for-byte (M7).
func EncodeSourcesSpec(sources []Source) (string, error) {
	if len(sources) == 0 || len(sources) > MaxSources {
		return "", ErrInvalidSources
	}
	var b strings.Builder
	b.WriteString(sourcesFramedPrefix)
	b.WriteString(strconv.Itoa(len(sources)))
	b.WriteByte('|')
	for _, src := range sources {
		t := strings.TrimSpace(src.Title)
		u := strings.TrimSpace(src.URL)
		if !IsValidUTF8(t) || !IsValidUTF8(u) {
			return "", ErrInvalidUTF8
		}
		if t == "" || len(t) > 120 || u == "" || len(u) > 256 || !IsSafeHTTPURL(u) {
			return "", ErrInvalidSources
		}
		b.WriteString(strconv.Itoa(len(t)))
		b.WriteByte(':')
		b.WriteString(t)
		b.WriteString(strconv.Itoa(len(u)))
		b.WriteByte(':')
		b.WriteString(u)
	}
	return b.String(), nil
}

// ParseSourcesSpec decodes either:
//  1. Canonical length-prefixed framing ("aegis-sources-v1|...", lossless for embedded \t/\n), OR
//  2. Human-friendly newline-delimited "Title\tURL" lines (for simple manual Actions entry).
func ParseSourcesSpec(spec string) ([]Source, error) {
	if !IsValidUTF8(spec) {
		return nil, ErrInvalidUTF8
	}
	if strings.HasPrefix(spec, sourcesFramedPrefix) {
		return parseFramedSourcesSpec(spec[len(sourcesFramedPrefix):])
	}

	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, ErrInvalidSources
	}
	lines := strings.Split(spec, "\n")
	if len(lines) == 0 || len(lines) > MaxSources {
		return nil, ErrInvalidSources
	}
	sources := make([]Source, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimRight(line, "\r")
		tab := strings.IndexByte(line, '\t')
		if tab <= 0 || tab >= len(line)-1 {
			return nil, ErrInvalidSourcesInput
		}
		sources = append(sources, Source{
			Title: strings.TrimSpace(line[:tab]),
			URL:   strings.TrimSpace(line[tab+1:]),
		})
	}
	return sources, nil
}

func parseFramedSourcesSpec(body string) ([]Source, error) {
	sep := strings.IndexByte(body, '|')
	if sep <= 0 {
		return nil, ErrInvalidSourcesInput
	}
	count, err := strconv.Atoi(body[:sep])
	if err != nil || count < 1 || count > MaxSources {
		return nil, ErrInvalidSources
	}
	rest := body[sep+1:]
	sources := make([]Source, 0, count)
	for i := 0; i < count; i++ {
		title, afterTitle, ok := readLengthPrefixedToken(rest)
		if !ok {
			return nil, ErrInvalidSourcesInput
		}
		u, afterURL, ok := readLengthPrefixedToken(afterTitle)
		if !ok {
			return nil, ErrInvalidSourcesInput
		}
		sources = append(sources, Source{Title: title, URL: u})
		rest = afterURL
	}
	if len(rest) != 0 {
		return nil, ErrInvalidSourcesInput
	}
	return sources, nil
}

func readLengthPrefixedToken(s string) (string, string, bool) {
	colon := strings.IndexByte(s, ':')
	if colon <= 0 || colon > 4 {
		return "", "", false
	}
	n, err := strconv.Atoi(s[:colon])
	if err != nil || n < 0 {
		return "", "", false
	}
	start := colon + 1
	if start+n > len(s) {
		return "", "", false
	}
	return s[start : start+n], s[start+n:], true
}

// ValidateEnvelope checks every structural, UTF-8, normalization, range, timestamp, and
// URL-host invariant on env. Callers with raw user strings should run NormalizeEnvelope first.
func ValidateEnvelope(env Envelope) error {
	if env.Version != EnvelopeVersion {
		return ErrInvalidVersion
	}
	if !IsValidSlug(env.CaseSlug) {
		return ErrInvalidSlug
	}
	if !IsValidSlug(env.ProtocolSlug) {
		return ErrInvalidSlug
	}
	if !IsValidUTF8(env.Claim) {
		return ErrInvalidUTF8
	}
	if len(env.Claim) == 0 {
		return ErrEmptyClaim
	}
	if strings.TrimSpace(env.Claim) != env.Claim {
		return ErrUnnormalizedText
	}
	if len(env.Claim) > 512 {
		return ErrClaimTooLong
	}
	if env.Verdict != VerdictConfirmed && env.Verdict != VerdictRefuted && env.Verdict != VerdictUncertain {
		return ErrInvalidVerdict
	}
	if env.ConfidenceBps < 0 || env.ConfidenceBps > BpsScale {
		return ErrInvalidConfidence
	}
	if len(env.Sources) == 0 || len(env.Sources) > MaxSources {
		return ErrInvalidSources
	}
	for _, src := range env.Sources {
		if !IsValidUTF8(src.Title) || !IsValidUTF8(src.URL) {
			return ErrInvalidUTF8
		}
		if src.Title == "" || len(src.Title) > 120 || src.URL == "" || len(src.URL) > 256 {
			return ErrInvalidSources
		}
		if strings.TrimSpace(src.Title) != src.Title || strings.TrimSpace(src.URL) != src.URL {
			return ErrUnnormalizedText
		}
		if !IsSafeHTTPURL(src.URL) {
			return ErrInvalidSources
		}
	}
	if !IsValidRFC3339UTC(env.IssuedAt) {
		return ErrInvalidIssuedAt
	}
	return nil
}

// CanonicalBytes produces an unambiguous, length-prefixed canonical byte encoding of env.
// Length-prefixing every field (`key=len:value\n`) prevents delimiter-injection and
// second-preimage ambiguity across fields.
func CanonicalBytes(env Envelope) ([]byte, error) {
	if err := ValidateEnvelope(env); err != nil {
		return nil, err
	}
	var b strings.Builder
	writeField(&b, "domain", "aegisledger.evidence.v1")
	writeField(&b, "version", strconv.Itoa(env.Version))
	writeField(&b, "case_slug", env.CaseSlug)
	writeField(&b, "protocol_slug", env.ProtocolSlug)
	writeField(&b, "claim", env.Claim)
	writeField(&b, "verdict", env.Verdict)
	writeField(&b, "confidence_bps", strconv.FormatInt(env.ConfidenceBps, 10))
	writeField(&b, "issued_at", env.IssuedAt)
	writeField(&b, "source_count", strconv.Itoa(len(env.Sources)))
	for i, src := range env.Sources {
		idx := strconv.Itoa(i)
		writeField(&b, "src_title_"+idx, src.Title)
		writeField(&b, "src_url_"+idx, src.URL)
	}
	return []byte(b.String()), nil
}

func writeField(b *strings.Builder, key, val string) {
	b.WriteString(key)
	b.WriteByte('=')
	b.WriteString(strconv.Itoa(len(val)))
	b.WriteByte(':')
	b.WriteString(val)
	b.WriteByte('\n')
}

// SealEnvelope validates env and computes its lowercase 64-hex SHA-256 tamper-evident seal.
func SealEnvelope(env Envelope) (string, error) {
	raw, err := CanonicalBytes(env)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:]), nil
}

// VerifySeal recomputes the SHA-256 seal of env and compares it in constant-length exact form
// against expectedSealHex. Returns (matched, computedSealHex, error).
func VerifySeal(env Envelope, expectedSealHex string) (bool, string, error) {
	if !IsValidHex64(expectedSealHex) {
		return false, "", ErrInvalidSealFormat
	}
	actual, err := SealEnvelope(env)
	if err != nil {
		return false, "", err
	}
	return constantTimeStringEqual(actual, expectedSealHex), actual, nil
}

func constantTimeStringEqual(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	var diff byte
	for i := 0; i < len(a); i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

// IsValidHex64 returns true iff s is exactly 64 lowercase hexadecimal characters.
func IsValidHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			return false
		}
	}
	return true
}
