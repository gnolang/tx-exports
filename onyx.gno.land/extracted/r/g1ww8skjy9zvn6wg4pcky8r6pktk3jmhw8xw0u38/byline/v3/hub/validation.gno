package hub

import (
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v3/mdproof"
)

func validateHandle(raw string) string {
	h, ok := mdproof.ValidateHandle(raw)
	if !ok {
		panic("handle must be 3-24 lowercase alphanumeric/underscore characters starting with a letter")
	}
	return h
}

func validateSlug(raw string) string {
	s, ok := mdproof.ValidateSlug(raw)
	if !ok {
		panic("slug must be 1-64 lowercase alphanumeric/hyphen characters")
	}
	return s
}

func parseLinks(packed string) []Link {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil
	}
	parts := strings.Split(packed, ";")
	if len(parts) > MaxLinks {
		panic("maximum 8 links allowed per profile")
	}
	var links []Link
	for _, part := range parts {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		sep := strings.Index(part, "|")
		if sep <= 0 || sep == len(part)-1 {
			panic("each link must be formatted as Label|URL")
		}
		label := strings.TrimSpace(part[:sep])
		rawURL := strings.TrimSpace(part[sep+1:])
		if len(label) == 0 || len(label) > MaxLinkLabelLen {
			panic("link label must be 1 to 32 characters")
		}
		safeURL, ok := mdproof.SanitizeURL(rawURL)
		if !ok {
			panic("link URL must be a valid https://, http://, or gno.land/ URL")
		}
		links = append(links, Link{Label: label, URL: safeURL})
	}
	return links
}

func parseTags(csv string) []string {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil
	}
	raw := strings.Split(csv, ",")
	var tags []string
	seen := make(map[string]bool)
	for _, item := range raw {
		t := strings.ToLower(strings.TrimSpace(item))
		if t == "" || seen[t] {
			continue
		}
		if len(t) > MaxTagLen {
			t = t[:MaxTagLen]
		}
		seen[t] = true
		tags = append(tags, t)
		if len(tags) >= MaxTags {
			break
		}
	}
	return tags
}
