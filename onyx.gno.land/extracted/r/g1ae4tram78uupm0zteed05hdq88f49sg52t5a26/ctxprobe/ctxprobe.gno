package ctxprobe

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

var last string

func info(tag string) string {
	var b strings.Builder
	b.WriteString(tag)
	b.WriteString(" height=" + strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(" origin=" + unsafe.OriginCaller().String())
	b.WriteString(" now=" + strconv.FormatInt(time.Now().Unix(), 10))
	pk, exp, paths, is := runtime.GetSessionInfo()
	b.WriteString(" isSession=" + strconv.FormatBool(is))
	b.WriteString(" pubKeyAddr=" + pk.String())
	b.WriteString(" expiresAt=" + strconv.FormatInt(exp, 10))
	b.WriteString(" allowPaths=[" + strings.Join(paths, "|") + "]")
	b.WriteString(" nPaths=" + strconv.Itoa(len(paths)))
	return b.String()
}

// Free read (vm/qeval) – non-crossing
func InfoView() string { return info("EVAL") }

// vm/qrender
func Render(path string) string { return info("RENDER(" + path + ")") + "\n--\nlast tx: " + last }

// tx
func InfoTx(cur realm) string {
	s := info("TX")
	s += " prev=" + cur.Previous().Address().String() + " prevIsUser=" + strconv.FormatBool(cur.Previous().IsUser())
	last = s
	return s
}
