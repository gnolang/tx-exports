package cast

import (
	"strconv"
	"strings"

	rifloo "gno.land/r/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/v1"
)

// rootInfo is the part of a Rifloo root this realm needs.
type rootInfo struct {
	Owner       string
	CanonHead   uint64
	Maintainers []string
}

// readRoot asks Rifloo for a root. Rifloo's getters return JSON, and because
// deployed Gno code never changes, the shape of that JSON is fixed: the reader
// below only has to handle what Rifloo v1 writes.
func readRoot(rootID uint64) (rootInfo, bool) {
	return parseRoot(rifloo.GetRoot(rootID))
}

func parseRoot(js string) (rootInfo, bool) {
	if js == "" || js == "null" {
		return rootInfo{}, false
	}
	owner, ok := stringField(js, "owner")
	if !ok || owner == "" {
		return rootInfo{}, false
	}
	headRaw, ok := numberField(js, "canonHead")
	if !ok {
		return rootInfo{}, false
	}
	head, err := strconv.ParseUint(headRaw, 10, 64)
	if err != nil {
		return rootInfo{}, false
	}
	return rootInfo{Owner: owner, CanonHead: head, Maintainers: stringList(js, "maintainers")}, true
}

// Rifloo escapes every quote inside string values, so the sequence "name": can only
// appear as a real key, never inside a title or other text.
func fieldStart(js, name string) int {
	marker := `"` + name + `":`
	i := strings.Index(js, marker)
	if i < 0 {
		return -1
	}
	return i + len(marker)
}

// stringField reads a string value that holds no escapes (addresses, ids, enums).
func stringField(js, name string) (string, bool) {
	i := fieldStart(js, name)
	if i < 0 || i >= len(js) || js[i] != '"' {
		return "", false
	}
	end := strings.IndexByte(js[i+1:], '"')
	if end < 0 {
		return "", false
	}
	return js[i+1 : i+1+end], true
}

func numberField(js, name string) (string, bool) {
	i := fieldStart(js, name)
	if i < 0 {
		return "", false
	}
	j := i
	for j < len(js) && js[j] >= '0' && js[j] <= '9' {
		j++
	}
	if j == i {
		return "", false
	}
	return js[i:j], true
}

// stringList reads an array of plain strings, such as a list of addresses.
func stringList(js, name string) []string {
	i := fieldStart(js, name)
	if i < 0 || i >= len(js) || js[i] != '[' {
		return nil
	}
	end := strings.IndexByte(js[i:], ']')
	if end < 0 {
		return nil
	}
	body := strings.TrimSpace(js[i+1 : i+end])
	if body == "" {
		return nil
	}
	out := []string{}
	for _, part := range strings.Split(body, ",") {
		out = append(out, strings.Trim(strings.TrimSpace(part), `"`))
	}
	return out
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
