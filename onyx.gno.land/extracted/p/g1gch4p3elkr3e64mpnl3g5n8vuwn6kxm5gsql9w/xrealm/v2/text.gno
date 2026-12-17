package xrealm

import (
	"strconv"
	"strings"
)

func int64Text(value int64) string {
	return strconv.FormatInt(value, 10)
}

func encodeField(value string) string {
	value = strings.ReplaceAll(value, "%", "%25")
	value = strings.ReplaceAll(value, "|", "%7C")
	value = strings.ReplaceAll(value, ":", "%3A")
	return value
}
