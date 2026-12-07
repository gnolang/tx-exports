# apijson

Pure Gno helpers for serving a versioned JSON API alongside a realm's Markdown.
The proposed Onyx import path is
`gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0`.
Responses use envelope version `1`.

## Usage

Dispatch only the `api` namespace through these helpers. Pass other paths,
including an empty path, to your existing Markdown renderer.

```go
import "gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0"

func Render(path string) string {
    route, api, err := apijson.ParseRoute(path)
    if !api {
        return renderMarkdown(path)
    }
    if err != nil {
        return apijson.Envelope(apijson.String(err.Error()), "")
    }
    return renderAPI(route)
}
```

The executable example implements `api/manifest` and paginates an AVL-backed
list at `api/items?limit=1`. Its first and final pages are shown below.
[Render filetest](filetests/z_render_filetest.gno)

```json
{"v":1,"data":["Ada"],"next":"v1.YWRh"}
{"v":1,"data":["Bob"],"next":null}
```

- `RoutePath` builds a path from a lowercase route name such as `tokens/my-list`.
  `ParseRoute` accepts `cursor` and `limit` options. Omit `cursor` for the first
  page. The default limit is 20 and the accepted range is 1–100.
- `Page` walks keys in ascending order and resumes strictly after the key
  encoded in `next`. Pass that token back as `cursor`. Empty and final pages
  have `next: null`. The cursor represents a key boundary in the current tree.
- `Manifest` returns a v1 envelope whose `data` contains the realm path and
  ordered route descriptors with names, Render paths, descriptions, and
  pagination flags.
- Use `String`, `Int64`, `Bool`, `Array`, and `Object` to build `data`.
  `Int64` writes exact decimal digits. Use a decimal JSON string for fields
  whose JavaScript consumers need to preserve integers beyond their safe range.

## Pinned API checks

The tagged Gno standard library provides `strings.Builder`, `strconv.FormatInt`,
`net/url.ParseQuery`, and `encoding/base64.RawURLEncoding`. It has no
`encoding/json`. The public JSON package in the tagged checkout offers
`Marshal(*Node)` and `Unmarshal`, with constructed numbers represented as
`float64` and string escaping delegated to Go-style `strconv.Quote`. The
builders here emit JSON-specific escapes and preserve integer digits.
[Pinned standard library](https://github.com/gnolang/gno/tree/v1.8.1-rc.1/gnovm/stdlibs) · [Pinned public encoder](https://github.com/gnolang/gno/blob/v1.8.1-rc.1/examples/gno.land/p/onbloc/json/v0/encode.gno)

`avl.Tree.Iterate` takes an inclusive start key and an exclusive end key.
An empty end is unbounded, and a callback returning `true` stops iteration.
The local tests exercise this API through the raw AVL tree and its read-only
wrapper. [Pinned AVL range traversal](https://github.com/gnolang/gno/blob/v1.8.1-rc.1/examples/gno.land/p/nt/avl/v0/node.gno#L322)

## Windows verification

Run from the repository root with the pinned installation. The temporary
workspace resolves AVL and its read-only wrapper from the tagged local source
checkout. [Windows Gno toolchain](../../../docs/verification/windows-gno-toolchain.md)

```powershell
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'Typeglass\toolchains'
$env:GNOROOT = Join-Path $root 'gno-v1.8.1-rc.1'
$gno = Join-Path $root 'gno-v1.8.1-rc.1-bin\gno.exe'
& $gno version
$revision = git -C $env:GNOROOT rev-parse HEAD
if ($LASTEXITCODE -or $revision -cne '296f29ac3a70e2110bdc84c0975aa43625b31132') {
  throw 'Unexpected Windows Gno source revision'
}

$package = (Resolve-Path -LiteralPath 'gno/p/apijson').Path
Push-Location -LiteralPath $package
try {
  & $gno fmt -imports=false -w . filetests/z_render_filetest.gno
  if ($LASTEXITCODE) { throw 'Gno format failed' }
  & $gno fmt -imports=false -diff . filetests/z_render_filetest.gno
  if ($LASTEXITCODE) { throw 'Gno format check failed' }
} finally { Pop-Location }

$work = Join-Path $env:TEMP ('typeglass-apijson-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
New-Item -ItemType File -Path (Join-Path $work 'gnowork.toml') | Out-Null
Copy-Item -LiteralPath $package -Destination (Join-Path $work 'apijson') -Recurse
$avl = Join-Path $env:GNOROOT 'examples/gno.land/p/nt/avl'
Copy-Item -LiteralPath (Join-Path $avl 'v0') -Destination (Join-Path $work 'avl') -Recurse
Copy-Item -LiteralPath (Join-Path $avl 'rotree/v0') -Destination (Join-Path $work 'rotree') -Recurse
$env:GNOHOME = Join-Path $work 'gno-home'
Push-Location -LiteralPath (Join-Path $work 'apijson')
try {
  & $gno lint .
  if ($LASTEXITCODE) { throw 'Gno lint failed' }
  & $gno test -v .
  if ($LASTEXITCODE) { throw 'Gno tests failed' }
} finally { Pop-Location }
```

The pinned Windows replay passed format, format check, lint, eight unit tests,
and the Render filetest. The filetest rendered `# Catalog` on the Markdown
path and returned both JSON pages and the manifest through the API paths.

## Onyx release preflight

On December 7, 2026, the official RPC reported `onyx-1` and build
`v1.8.1-rc.1`. At the start of the read-only preflight, the node reported
height `1688614`. The package metadata queries returned these statuses.

| Package | `vm/qpkgmeta_json` status |
| --- | --- |
| `gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0` | `absent` |
| `gno.land/p/nt/avl/v0` | `live` |
| `gno.land/p/nt/avl/rotree/v0` | `live` |

The runtime imports Gno standard-library packages and `avl/v0`. The
read-only tree wrapper is a test dependency. All imports are available.
The Onyx names verifier returned true for the namespace owner, and the local
`typeglass-onyx` key resolved to that address.

The proposed gas limit is `10000000`. The `10000ugnot` fee follows the rate
returned by `auth/gasprice` of `1ugnot` per 1,000 gas. The proposed
`5000000ugnot` storage cap covers 50,000 accounted bytes at the reported
rate of `100ugnot` per byte. Actual gas and storage charges are pending
simulation.

From the repository root, the proposed command enters the pinned CLI's
signing path with `-broadcast=true` and exits through its dry-run branch
with `-simulate=only`. The simulation remains unexecuted.
[Pinned signing code](https://github.com/gnolang/gno/blob/v1.8.1-rc.1/tm2/pkg/crypto/keys/client/maketx.go#L253-L320)
· [Pinned dry-run branch](https://github.com/gnolang/gno/blob/v1.8.1-rc.1/tm2/pkg/crypto/keys/client/broadcast.go#L133)

```powershell
$root = Join-Path $env:LOCALAPPDATA 'Typeglass\toolchains'
$gnokey = Join-Path $root 'gno-v1.8.1-rc.1-bin\gnokey.exe'
$keyHome = Join-Path $env:APPDATA 'gno'
$pkgDir = (Resolve-Path -LiteralPath 'gno/p/apijson').Path
$pkgPath = 'gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0'
& $gnokey maketx addpkg -broadcast=true -simulate=only `
  -remote 'https://rpc.onyx.testnets.gno.land:443' -chainid 'onyx-1' `
  -home $keyHome -pkgdir $pkgDir -pkgpath $pkgPath `
  -gas-wanted 10000000 -gas-fee '10000ugnot' -max-deposit '5000000ugnot' `
  'typeglass-onyx'
```
