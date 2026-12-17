package supplysignal

import (
	"strconv"
	"strings"
	"unicode"
)

// Keep contact data out of free text. Accept letters, not digits (including
// non-ASCII digits), email handles, URLs, markup or invisible controls.
// These checks are guardrails, not a way to infer the meaning of prose.
func plainText(field, raw string, limit int, prose bool) string {
	if len(raw) > limit {
		panic(field + " exceeds " + strconv.Itoa(limit) + " bytes")
	}
	s := strings.Trim(raw, " ")
	for i, r := range s {
		switch {
		case unicode.IsLetter(r), r == ' ', r == '-', r == '\'', r == '’', r == ',':
		case prose && (r == '!' || r == '?' || r == ':'):
		case prose && r == '.' && (i+1 == len(s) || s[i+1] == ' '):
		default:
			panic(field + ": use plain words, no digits, links or private details")
		}
	}
	checkWords(field, s)
	return s
}

// Match whole words, including across punctuation and URL separators. Never
// copy rejected input into an error, log or event.
func checkWords(field, s string) {
	words := strings.FieldsFunc(strings.ToLower(s), func(r rune) bool {
		return !unicode.IsLetter(r)
	})
	if len(words) == 0 {
		panic(field + " is required")
	}
	numbers := 0
	for _, w := range words {
		switch w {
		case "street", "st", "road", "rd", "avenue", "ave", "boulevard", "blvd", "lane", "ln", "drive", "dr", "court", "ct", "alley", "apartment", "apt", "suite", "unit", "floor", "flat", "postcode", "zip", "address":
			panic("Use a broad area, not a street or home address")
		case "phone", "mobile", "call", "sms", "email", "whatsapp", "name", "birthday", "dob", "ssn", "passport", "license", "diagnosis", "diagnosed", "patient", "password", "mnemonic", "secret", "account", "iban":
			panic("Leave out contact and personal information")
		case "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine":
			numbers++
			if numbers >= 3 {
				panic("Do not include personal numbers")
			}
		default:
			numbers = 0
		}
	}
}

const linkError = "Use a public HTTPS group link with a simple domain and path, or leave it blank"

// A deliberately small HTTPS subset: no userinfo, IP literals, ports,
// digits, percent-encoding, query strings, fragments or tracking parameters.
func groupLink(raw string) string {
	if len(raw) > 120 {
		panic(linkError)
	}
	s := strings.Trim(raw, " ")
	if s == "" {
		return ""
	}
	if !strings.HasPrefix(s, "https://") {
		panic(linkError)
	}
	rest := strings.TrimPrefix(s, "https://")
	host, path, _ := strings.Cut(rest, "/")
	parts := strings.Split(host, ".")
	if len(parts) < 2 || len(parts[len(parts)-1]) < 2 {
		panic(linkError)
	}
	for _, label := range parts {
		checkSlug(label, false)
	}
	if path != "" {
		segments := strings.Split(strings.TrimSuffix(path, "/"), "/")
		if len(segments) > 2 {
			panic(linkError)
		}
		for _, segment := range segments {
			checkSlug(segment, true)
		}
	}
	checkWords("Contact", rest)
	return s
}

func checkSlug(s string, path bool) {
	if s == "" || len(s) > 63 {
		panic(linkError)
	}
	for i, r := range s {
		if ('a' <= r && r <= 'z') || ('A' <= r && r <= 'Z') {
			continue
		}
		if i > 0 && i+1 < len(s) && (r == '-' || (path && r == '_')) {
			continue
		}
		panic(linkError)
	}
}
