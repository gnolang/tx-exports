package hub

import (
	"strings"
)

func validateHandle(h string) string {
	h = strings.TrimSpace(strings.ToLower(h))
	if len(h) < MinHandleLen || len(h) > MaxHandleLen {
		panic("handle must be 3 to 24 characters")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isSep := c == '-' || c == '_'
		if !isLower && !isDigit && !isSep {
			panic("handle may only contain lowercase letters, digits, '-' or '_'")
		}
		if (i == 0 || i == len(h)-1) && isSep {
			panic("handle cannot start or end with '-' or '_'")
		}
	}
	// Reserve top-level route prefixes
	if h == "admin" || h == "api" || h == "explore" || h == "studio" || h == "new" {
		panic("handle is reserved")
	}
	return h
}

func validateSlug(s string) string {
	s = strings.TrimSpace(strings.ToLower(s))
	if len(s) < 2 || len(s) > MaxSlugLen {
		panic("slug must be 2 to 64 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' {
			panic("slug may only contain lowercase letters, digits, or '-'")
		}
	}
	return s
}

func validateSafeURL(u string) string {
	u = strings.TrimSpace(u)
	if len(u) == 0 || len(u) > MaxLinkURLLen {
		panic("link URL must be 1 to 200 characters")
	}
	lower := strings.ToLower(u)
	if !strings.HasPrefix(lower, "https://") && !strings.HasPrefix(lower, "http://") && !strings.HasPrefix(lower, "gno.land/") {
		panic("link URL must start with https://, http://, or gno.land/")
	}
	if strings.Contains(u, " ") || strings.Contains(u, "\"") || strings.Contains(u, "<") || strings.Contains(u, ">") {
		panic("link URL contains invalid characters")
	}
	return u
}

// parseLinks parses newline-separated "Label|URL" pairs into validated Links.
func parseLinks(packed string) []Link {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil
	}
	rawLines := strings.Split(packed, "\n")
	var links []Link
	for _, line := range rawLines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if len(links) >= MaxLinks {
			panic("maximum 8 links allowed")
		}
		sep := strings.Index(line, "|")
		if sep <= 0 || sep >= len(line)-1 {
			panic("each link must use 'Label|URL' format")
		}
		label := strings.TrimSpace(line[:sep])
		url := validateSafeURL(line[sep+1:])
		if len(label) == 0 || len(label) > MaxLinkLabelLen {
			panic("link label must be 1 to 32 characters")
		}
		links = append(links, Link{Label: label, URL: url})
	}
	return links
}

func parseTags(csv string) []string {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil
	}
	parts := strings.Split(csv, ",")
	var tags []string
	for _, p := range parts {
		t := strings.TrimSpace(strings.ToLower(p))
		if t == "" {
			continue
		}
		if len(tags) >= MaxTags {
			break
		}
		if len(t) > MaxTagLen {
			t = t[:MaxTagLen]
		}
		tags = append(tags, t)
	}
	return tags
}
