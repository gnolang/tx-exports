package svgprobe

import "encoding/base64"

func Render(path string) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40"><rect width="120" height="40" fill="#1a1a1a"/><text x="10" y="26" fill="#7CFC00">PASS</text></svg>`
	return "# SVG probe\n\n![gauge](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n"
}
