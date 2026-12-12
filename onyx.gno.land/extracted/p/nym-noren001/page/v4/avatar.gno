package page

import (
	"strings"

	"gno.land/p/nym-noren001/noren/v3"
)

// AvatarPixels is the size a photo is asked for. gnoweb shows an image at its
// own size and markdown cannot set one, so the photo is fetched small instead.
const AvatarPixels = "128"

// SizedAvatar asks the photo's host for a small version: GitHub avatars take
// an s=<pixels> parameter, imgur serves a 160-pixel thumbnail when "t" follows
// the image id. Other sources (ipfs://, SVG data URIs) are shown as they are.
// The stored value is unchanged. A #fragment is dropped first (it would end up
// inside the query), and a sized address that would no longer pass the photo
// check falls back to the photo as stored, so a long but valid photo is never
// replaced by Koban (audit PAGE-8).
func SizedAvatar(a string) string {
	if i := strings.Index(a, "#"); i >= 0 && !strings.HasPrefix(a, "data:") {
		a = a[:i]
	}
	sized := sizedAvatar(a)
	if noren.CheckAvatar(sized) != nil {
		return a
	}
	return sized
}

func sizedAvatar(a string) string {
	const gh = "https://avatars.githubusercontent.com/"
	const imgur = "https://i.imgur.com/"
	switch {
	case strings.HasPrefix(a, gh):
		base, query := a, ""
		if i := strings.Index(a, "?"); i >= 0 {
			base, query = a[:i], a[i+1:]
		}
		kept := []string{}
		for _, kv := range strings.Split(query, "&") {
			if kv != "" && !strings.HasPrefix(kv, "s=") && !strings.HasPrefix(kv, "size=") {
				kept = append(kept, kv)
			}
		}
		kept = append(kept, "s="+AvatarPixels)
		return base + "?" + strings.Join(kept, "&")
	case strings.HasPrefix(a, imgur):
		file := a[len(imgur):]
		dot := strings.LastIndex(file, ".")
		if dot < 5 || dot > 8 || strings.ContainsAny(file, "/?#") || !isAlnum(file[:dot]) {
			return a
		}
		return imgur + file[:dot] + "t" + file[dot:]
	}
	return a
}

func isAlnum(s string) bool {
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9') {
			return false
		}
	}
	return true
}
