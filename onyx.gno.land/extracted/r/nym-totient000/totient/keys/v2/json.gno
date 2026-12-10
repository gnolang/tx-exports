package keys

import (
	"strconv"
	"time"
)

// JSON describes the registry for apps: trust settings, every key with its
// status, and the recent event log (newest last).
func JSON() string {
	out := `{"admin":` + jsonString(admin.String()) +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"govDelay":` + strconv.FormatInt(GovDelay, 10) +
		`,"threshold":` + strconv.Itoa(threshold) +
		`,"delay":` + strconv.FormatInt(Delay, 10) +
		`,"lifetime":` + strconv.FormatInt(Lifetime, 10) +
		`,"now":` + strconv.FormatInt(time.Now().Unix(), 10) +
		`,"attesters":[`
	for i, a := range attesters {
		if i > 0 {
			out += ","
		}
		out += jsonString(a.String())
	}
	out += `],"keys":[`
	first := true
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*Key)
		if !first {
			out += ","
		}
		first = false
		out += `{"kid":` + jsonString(k.Kid) +
			`,"status":` + jsonString(Status(k.Kid)) +
			`,"approvals":` + strconv.Itoa(countCurrent(k.Approvals)) +
			`,"renewals":` + strconv.Itoa(k.Renewals) +
			`,"activeFrom":` + strconv.FormatInt(k.ActiveFrom, 10) +
			`,"expires":` + strconv.FormatInt(k.Expires, 10) + `}`
		return false
	})
	out += `],"events":[`
	first = true
	logs.Iterate("", "", func(_ string, v any) bool {
		if !first {
			out += ","
		}
		first = false
		out += jsonString(v.(string))
		return false
	})
	return out + `]}`
}

// jsonString quotes s as a JSON string, escaping quotes, backslashes and
// control characters. Invalid UTF-8 bytes are replaced with U+FFFD.
func jsonString(s string) string {
	const hexd = "0123456789abcdef"
	out := make([]byte, 0, len(s)+2)
	out = append(out, '"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			out = append(out, '\\', byte(r))
		case r < 0x20 || r == 0x7f:
			out = append(out, '\\', 'u', '0', '0', hexd[r>>4], hexd[r&0xf])
		default:
			out = append(out, string(r)...)
		}
	}
	return string(append(out, '"'))
}
