package release_relay

import (
	"strconv"
)

type version struct {
	digest   string
	approved bool
}

// Set at build time for this instance. Empty is intentionally disabled.
var configuredMaker = address("g1ptrldnhgp0rey5je4yedsc5qhw4pws3ncxhmha")
var writer address
var reviewer address
var versions []version

func Enroll(cur realm, independentReviewer address, digest string) string {
	actor, ok := directActor(cur)
	if !ok {
		return "direct user required"
	}
	return enroll(actor, independentReviewer, digest)
}

func Replace(cur realm, expected int, digest string) string {
	actor, ok := directActor(cur)
	if !ok {
		return "direct user required"
	}
	return replace(actor, expected, digest)
}

func Approve(cur realm, expected int, digest string) string {
	actor, ok := directActor(cur)
	if !ok {
		return "direct user required"
	}
	return approve(actor, expected, digest)
}

func directActor(cur realm) (address, bool) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		return address(""), false
	}
	return prev.Address(), true
}

func validDigest(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
func enroll(actor, nextReviewer address, digest string) string {
	if configuredMaker == "" || actor != configuredMaker {
		return "configured maker only"
	}
	if len(versions) != 0 {
		return "already enrolled"
	}
	if actor == "" || nextReviewer == "" || actor == nextReviewer {
		return "different reviewer required"
	}
	if !validDigest(digest) {
		return "invalid SHA-256"
	}
	writer, reviewer = actor, nextReviewer
	versions = append(versions, version{digest: digest})
	return "recorded"
}
func replace(actor address, expected int, digest string) string {
	n := len(versions)
	if n == 0 || actor != writer {
		return "writer only"
	}
	if expected != n {
		return "stale version"
	}
	if !validDigest(digest) {
		return "invalid SHA-256"
	}
	if digest == versions[n-1].digest {
		return "unchanged digest"
	}
	versions = append(versions, version{digest: digest})
	return "recorded"
}
func approve(actor address, expected int, digest string) string {
	n := len(versions)
	if n == 0 || actor != reviewer {
		return "reviewer only"
	}
	if expected != n || digest != versions[n-1].digest {
		return "stale version or digest"
	}
	if versions[n-1].approved {
		return "already approved"
	}
	v := versions[n-1]
	v.approved = true
	versions[n-1] = v
	return "approved"
}
func Render(path string) string {
	n := len(versions)
	if n == 0 {
		return "# Release Relay\nNo release recorded."
	}
	i := n
	if path != "" {
		parsed, err := strconv.Atoi(path)
		if err != nil || parsed < 1 || parsed > n {
			return "Version not found."
		}
		i = parsed
	}
	v := versions[i-1]
	status := "Awaiting independent review"
	if v.approved {
		status = "Independently approved"
	}
	if i != n {
		status += " (archived; does not approve the current version)"
	}
	return "# Release Relay\n\nVersion " + strconv.Itoa(i) + " — " + status + "\n\nSHA-256: `" + v.digest + "`"
}
