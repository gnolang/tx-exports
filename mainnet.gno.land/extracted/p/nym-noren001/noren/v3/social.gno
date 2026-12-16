package noren

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Social is one social profile shown as a logo under a page's header.
type Social struct {
	Kind string // a key from SocialKinds, such as "github"
	URL  string
}

type socialKind struct {
	Key   string
	Name  string
	Color string
	// Hosts the URL must be on (the host itself or a subdomain of it). Empty
	// means any http(s) host: a personal website, or a Mastodon server.
	Hosts []string
	Path  string // a 24x24 SVG path
}

// websitePath is a globe, drawn for Noren (the other logos come from Simple
// Icons).
const websitePath = "M12 1.5a10.5 10.5 0 1 0 0 21 10.5 10.5 0 0 0 0-21Zm7.4 6h-3.1a16 16 0 0 0-1.4-3.7 8.6 8.6 0 0 1 4.5 3.7ZM12 3.5c.9 1.1 1.7 2.5 2.2 4H9.8c.5-1.5 1.3-2.9 2.2-4ZM3.7 14a8.7 8.7 0 0 1 0-4h3.4a16.4 16.4 0 0 0 0 4H3.7Zm.9 2.5h3.1c.3 1.3.8 2.6 1.4 3.7a8.6 8.6 0 0 1-4.5-3.7Zm3.1-9H4.6a8.6 8.6 0 0 1 4.5-3.7c-.6 1.1-1.1 2.4-1.4 3.7ZM12 20.5c-.9-1.1-1.7-2.5-2.2-4h4.4c-.5 1.5-1.3 2.9-2.2 4Zm2.6-6.5H9.4a14.4 14.4 0 0 1 0-4h5.2a14.4 14.4 0 0 1 0 4Zm.3 6.2c.6-1.1 1.1-2.4 1.4-3.7h3.1a8.6 8.6 0 0 1-4.5 3.7Zm2-6.2a16.4 16.4 0 0 0 0-4h3.4a8.7 8.7 0 0 1 0 4h-3.4Z"

// SocialKind describes one kind of social link for editors and other realms.
type SocialKind struct {
	Key  string
	Name string
}

// SocialKinds lists the social links a page can show, in display order.
func SocialKinds() []SocialKind {
	out := make([]SocialKind, 0, len(socialKinds))
	for _, k := range socialKinds {
		out = append(out, SocialKind{Key: k.Key, Name: k.Name})
	}
	return out
}

func kindByKey(key string) (socialKind, bool) {
	for _, k := range socialKinds {
		if k.Key == key {
			return k, true
		}
	}
	return socialKind{}, false
}

// urlHost returns the lower-cased host of a URL that already passed CheckURL,
// without a port.
func urlHost(u string) string {
	rest := u[strings.Index(u, "://")+3:]
	if i := strings.IndexAny(rest, "/?#"); i >= 0 {
		rest = rest[:i]
	}
	if i := strings.LastIndex(rest, ":"); i >= 0 {
		rest = rest[:i]
	}
	return strings.ToLower(rest)
}

// CheckSocial accepts a known kind whose URL is a valid link on one of that
// kind's hosts, so a "GitHub" logo always leads to GitHub.
func CheckSocial(s Social) error {
	k, ok := kindByKey(s.Kind)
	if !ok {
		return ErrUnknownSocial
	}
	if err := CheckURL(s.URL); err != nil {
		return err
	}
	if k.Key == "mastodon" {
		// Mastodon runs on many servers, so its logo needs a profile address,
		// https://<server>/@name, rather than any page on any site.
		rest := s.URL[strings.Index(s.URL, "://")+3:]
		at := strings.Index(rest, "/@")
		if at < 0 || at+2 >= len(rest) || strings.ContainsAny(rest[at+2:], "/?#") {
			return ErrSocialHost
		}
		return nil
	}
	if len(k.Hosts) == 0 {
		return nil
	}
	host := urlHost(s.URL)
	for _, h := range k.Hosts {
		if host == h || strings.HasSuffix(host, "."+h) {
			if carriesURL(s.URL) {
				return ErrSocialHost
			}
			return nil
		}
	}
	return ErrSocialHost
}

// carriesURL reports a link that hands its visitor on to another address in
// its path or query, the way a site's redirect page does (audit PAGE-7).
func carriesURL(u string) bool {
	rest := strings.ToLower(u[strings.Index(u, "://")+3:])
	if i := strings.IndexAny(rest, "/?#"); i >= 0 {
		rest = rest[i:]
	} else {
		return false
	}
	for _, m := range []string{"http:", "https:", "http%3a", "https%3a", "%2f%2f", "//", "redirect", "/away", "/l.php", "url="} {
		if strings.Contains(rest, m) {
			return true
		}
	}
	return false
}

func checkSocials(list []Social) error {
	if len(list) > MaxSocials {
		return ErrTooMany
	}
	for i, s := range list {
		if err := CheckSocial(s); err != nil {
			return err
		}
		for _, t := range list[:i] {
			if t.Kind == s.Kind && t.URL == s.URL {
				return ErrDuplicate
			}
		}
	}
	return nil
}

// EncodeSocials stores the list in one slot: one per line, the kind and URL
// separated by a tab.
func EncodeSocials(list []Social) string {
	parts := make([]string, 0, len(list))
	for _, s := range list {
		parts = append(parts, s.Kind+"\t"+s.URL)
	}
	return strings.Join(parts, "\n")
}

// DecodeSocials reverses EncodeSocials and validates the result.
func DecodeSocials(s string) ([]Social, error) {
	if s == "" {
		return nil, nil
	}
	lines := strings.Split(s, "\n")
	if len(lines) > MaxSocials {
		return nil, ErrTooMany
	}
	out := make([]Social, 0, len(lines))
	for _, line := range lines {
		kind, url, ok := strings.Cut(line, "\t")
		if !ok {
			return nil, ErrUnknownSocial
		}
		out = append(out, Social{Kind: kind, URL: url})
	}
	if err := checkSocials(out); err != nil {
		return nil, err
	}
	return out, nil
}

// socialBadge is the logo on a white rounded square, so dark logos stay
// visible on gnoweb's dark theme.
func socialBadge(k socialKind) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="-5 -5 34 34" width="34" height="34">` +
		`<rect x="-4.5" y="-4.5" width="33" height="33" rx="9" fill="#ffffff" stroke="#e6e1ec"/>` +
		`<path fill="` + k.Color + `" d="` + k.Path + `"/></svg>`
}

// linkDest makes a URL safe as a markdown link destination: CheckURL already
// refused spaces, quotes and angle brackets; parentheses are percent-encoded.
func linkDest(u string) string {
	// The sanitized form, as gnoweb would read it (audit PAGE-6).
	if s := sanitize.URL(u); s != "" {
		u = s
	}
	u = strings.ReplaceAll(u, "(", "%28")
	return strings.ReplaceAll(u, ")", "%29")
}

// RenderSocials draws the logos on one line, each a link to the profile.
func RenderSocials(list []Social) string {
	var parts []string
	for _, s := range list {
		if CheckSocial(s) != nil {
			continue
		}
		k, _ := kindByKey(s.Kind)
		parts = append(parts, "[!["+Text(k.Name)+"]("+svgDataURI(socialBadge(k))+")]("+linkDest(s.URL)+")")
	}
	if len(parts) == 0 {
		return ""
	}
	return strings.Join(parts, " ") + "\n\n"
}
