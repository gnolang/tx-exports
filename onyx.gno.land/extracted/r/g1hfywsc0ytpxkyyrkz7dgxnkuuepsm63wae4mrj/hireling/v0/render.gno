package hireling

const v0Warning = "**Test deployment (v0). Coins sent to this realm cannot be withdrawn. Use only small amounts of testnet GNOT.**"

func Render(path string) string {
	return v0Warning + "\n\n# Hireling\n\nNot implemented yet."
}
