package yonderpost

import (
	"strconv"
	"strings"

	yonder "gno.land/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder"
	users "gno.land/r/sys/users"
)

// The JSON read API, for apps such as a web front end. Read it through
// Render, for example with gno-js-client's getRenderOutput(pkgPath, path):
//
//	"api/stats"               how many postcards have been sent
//	"api/latest"              the newest postcards
//	"api/card/N"              postcard number N
//	"api/mail/ADDR?n=20"      the postcards sent to ADDR, newest first (n up to 50)
//	"api/messages"            the six messages a postcard can carry

func renderAPI(route, query string) string {
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "api/stats":
		return "{\"count\":" + itoa(total) + "}"
	case route == "api/latest":
		out := "{\"cards\":["
		for i := len(recent) - 1; i >= 0; i-- {
			if i < len(recent)-1 {
				out += ","
			}
			out += cardJSON(recent[i])
		}
		return out + "]}"
	case len(parts) == 3 && parts[1] == "card":
		id, err := strconv.ParseInt(parts[2], 10, 64)
		if c := cardByID(id); err == nil && c != nil {
			return cardJSON(c)
		}
		return apiError("no such postcard")
	case len(parts) == 3 && parts[1] == "mail":
		if !address(parts[2]).IsValid() {
			return apiError("not a wallet address")
		}
		n, err := strconv.Atoi(queryValue(query, "n"))
		if err != nil || n < 1 {
			n = 20
		}
		if n > 50 {
			n = 50
		}
		out := "{\"addr\":" + jstr(parts[2]) + ",\"count\":" + itoa(mailCount(parts[2])) + ",\"cards\":["
		for i, c := range mailOf(parts[2], n) {
			if i > 0 {
				out += ","
			}
			out += cardJSON(c)
		}
		return out + "]}"
	case route == "api/messages":
		out := "{\"messages\":["
		for i, m := range messages {
			if i > 0 {
				out += ","
			}
			out += "[" + jstr(m[0]) + "," + jstr(m[1]) + "]"
		}
		return out + "]}"
	}
	return apiError("no such API path: see api.gno in the realm's source")
}

func cardJSON(c *Postcard) string {
	return "{\"id\":" + itoa(c.ID) + ",\"from\":" + jstr(c.From.String()) + ",\"fromUser\":" + jstr(userName(c.From)) +
		",\"to\":" + jstr(c.To.String()) + ",\"toUser\":" + jstr(userName(c.To)) + ",\"x\":" + itoa(c.X) + ",\"y\":" + itoa(c.Y) +
		",\"star\":" + jstr(c.Star) + ",\"nickname\":" + jstr(yonder.StarNickname(c.X, c.Y)) + ",\"message\":" + strconv.Itoa(c.Message) +
		",\"lines\":[" + jstr(messages[c.Message][0]) + "," + jstr(messages[c.Message][1]) + "],\"height\":" + itoa(c.Height) + "}"
}

func userName(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return u.Name()
	}
	return ""
}

func apiError(msg string) string { return "{\"error\":" + jstr(msg) + "}" }

// jstr writes s as a JSON string.
func jstr(s string) string {
	out := "\""
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			out += "\\" + s[i:i+1]
		case c < 0x20:
			out += "\\u00" + "0123456789abcdef"[c>>4:c>>4+1] + "0123456789abcdef"[c&15:c&15+1]
		default:
			out += s[i : i+1]
		}
	}
	return out + "\""
}
