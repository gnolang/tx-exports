// Package home is a spike for Noren: it checks that a minimal home realm in an
// address namespace is shown by gnoweb on the user's /u/<address> profile page,
// and measures what such a deploy costs. It holds no state and takes no input.
package home

// Render returns the profile page. The path is ignored, so no visitor input is
// ever written into the output.
func Render(_ string) string {
	return `<gno-columns>
## 暖簾 Noren spike

A home realm deployed in an address namespace.
<gno-columns-sep />
> [!TIP]
> If you can read this on /u/<address>, gnoweb shows home realms for
> addresses without a registered name.
</gno-columns>

- 🛍️ [Sticker shop](https://example.com)
- ▶️ [Speedpaints](https://example.com)
`
}
