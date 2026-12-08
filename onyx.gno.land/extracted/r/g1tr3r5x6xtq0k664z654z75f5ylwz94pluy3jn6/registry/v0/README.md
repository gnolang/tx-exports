# Typeglass manifest registry

Proposed Onyx realm path
`gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/registry/v0`.

## Publish and update

`Publish` creates a manifest and `Update` replaces one. Both take the same seven
string arguments after the VM-supplied `cur realm` parameter.

| Argument | Format |
| --- | --- |
| `realmPath` | Exact `gno.land/r/<g1-address>/<realm>` path, at most 240 bytes. Nested realm paths and version suffixes are accepted. |
| `description` | Nonblank UTF-8, up to 512 bytes. Tabs and newlines are allowed. Other control characters are rejected. |
| `units` | Comma-separated `target=unit` hints, such as `GetTab.Amount=ugnot`. Units start with an ASCII letter and may contain letters, digits, `%`, `/`, `_`, and `-`. A standalone `%` is also valid. Each unit uses at most 32 bytes. |
| `riskFlags` | Comma-separated flags from `payable`, `mutates-state`, `admin-only`, `experimental`, and `deprecated`. |
| `suggestedWidgets` | Comma-separated `target=widget` hints. Widgets are `text`, `textarea`, `number`, `checkbox`, `address`, or `amount`. |
| `descriptions` | Two-column CSV with no header. Each record is `target,description`. Set the target to `Function` or `Function.parameter`. Each description follows the same UTF-8 and 512-byte rules as the realm description. |
| `functionRiskFlags` | Comma-separated `Function=flag\|flag` entries. A function takes one or more of `payable`, `moves-funds`, `grows-storage`, and `admin-only`. Flag and target names are case-sensitive. |

Supply an empty string for an empty list. Each list allows up to 16 entries and
2,048 input bytes. Targets are at most 96 bytes. Each identifier starts with
an ASCII letter or underscore and may also contain digits after the first
character. Units and widgets can have multiple dot-separated identifiers.
Duplicate targets within a list and duplicate flags within the same scope
are rejected. The complete serialized manifest is capped at 4,096 bytes,
including the envelope and JSON escaping.

For descriptions, separate CSV records with LF or CRLF. Quote fields that
contain commas, quotes, or line breaks, and encode a literal quote inside a
quoted field as two quotes. Blank lines are skipped and CRLF normalizes to
LF. Description text retains spaces. The function risk list uses a literal
pipe between flags and takes no spaces around delimiters.

The last two string arguments in the example below are shown as Gno string
literals. Decode the literals when passing raw string arguments to a transaction.

```go
"GetTab,\"Read a tab, including members.\"\nGetTab.tabID,Tab identifier"
"Settle=payable|moves-funds,OpenTab=grows-storage|admin-only"
```

Both writes require the current realm frame and a direct user as the previous
frame. The registry takes the publisher from that frame and compares its
canonical address with the full namespace segment. Publishing an existing
record and updating a missing one are rejected. Validation finishes before the
registry writes the record.

## Read a manifest

Call `Lookup(realmPath)` or pass `api/manifest/<address>/<realm>` to `Render`.
Append any nested or versioned segments as part of the realm suffix. Render's
API route accepts no query options. For RPC, use `abci_query` with `params.path`
set to `vm/qeval_json` and `params.data` set to the UTF-8 Base64 encoding of a
fully qualified expression such as:

```go
gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/registry/v0.Lookup("gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0")
```

Decode `result.response.ResponseBase.Data` from Base64 after checking the RPC
and ABCI errors. Require one typed result with `T["@type"]` equal to
`"/gno.PrimitiveType"`, `T.value` equal to `"16"`, and `V["@type"]` equal
to `"/gno.StringValue"`. Parse `results[0].V.value` as JSON. A found entry
has this shape.

```json
{
  "v": 1,
  "data": {
    "realm": "gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0",
    "publisher": "g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6",
    "description": "Example catalog",
    "units": [{ "target": "GetTab.Amount", "unit": "ugnot" }],
    "riskFlags": ["experimental"],
    "suggestedWidgets": [{ "target": "GetTab.tabID", "widget": "number" }],
    "descriptions": [
      { "target": "GetTab", "description": "Read a tab, including members." },
      { "target": "GetTab.tabID", "description": "Tab identifier" }
    ],
    "functionRiskFlags": [
      { "target": "Settle", "flags": ["payable", "moves-funds"] },
      { "target": "OpenTab", "flags": ["grows-storage", "admin-only"] }
    ]
  },
  "next": null
}
```

For a found entry, all list fields are present and empty lists are `[]`.
Entries and flags retain their input order. Match description targets to the
exact function and parameter names in the discovered signature. Match function
risk targets to the exact function name. Treat them as publisher-provided
metadata alongside the separate realm-level description and risk flags.

A valid path without a record returns `{"v":1,"data":null,"next":null}`.
Malformed paths raise an error. The envelope uses the live `apijson/v0`
package and keeps wire version `1`.

## Verify package status before applying metadata

The registry verifies namespace ownership. `chain.PackageAddress` derives
an address from a path and provides no package-existence evidence. Before
applying metadata, the consumer queries `vm/qpkgmeta_json` on the same network
as the registry and target realm. It requires the returned `path` to equal
the requested canonical path and `status` to equal `"live"`.
[Namespace ownership evidence](../../../docs/verification/gno-namespace-ownership.md)

## Windows verification

Run from the repository root with the pinned Windows installation. The
temporary workspace uses the checkout's `apijson/v0` sources and the tagged
AVL package. [Windows Gno toolchain](../../../docs/verification/windows-gno-toolchain.md)

```powershell
$ErrorActionPreference = 'Stop'
$toolchains = Join-Path $env:LOCALAPPDATA 'Typeglass\toolchains'
$env:GNOROOT = Join-Path $toolchains 'gno-v1.8.1-rc.1'
$gno = Join-Path $toolchains 'gno-v1.8.1-rc.1-bin\gno.exe'
& $gno version
if ($LASTEXITCODE) { throw 'Gno version check failed' }
$revision = git -C $env:GNOROOT rev-parse HEAD
if ($LASTEXITCODE -or $revision -cne '296f29ac3a70e2110bdc84c0975aa43625b31132') {
  throw 'Unexpected Gno source revision'
}

$registry = (Resolve-Path -LiteralPath 'gno/r/registry').Path
$apijson = (Resolve-Path -LiteralPath 'gno/p/apijson').Path
Push-Location -LiteralPath $registry
try {
  & $gno fmt -imports=false -w .
  if ($LASTEXITCODE) { throw 'Gno format failed' }
  & $gno fmt -imports=false -diff .
  if ($LASTEXITCODE) { throw 'Gno format check failed' }
} finally { Pop-Location }

$work = Join-Path $env:TEMP ('typeglass-registry-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
New-Item -ItemType File -Path (Join-Path $work 'gnowork.toml') | Out-Null
Copy-Item -LiteralPath $registry -Destination (Join-Path $work 'registry') -Recurse
Copy-Item -LiteralPath $apijson -Destination (Join-Path $work 'apijson') -Recurse
$avl = Join-Path $env:GNOROOT 'examples/gno.land/p/nt/avl/v0'
Copy-Item -LiteralPath $avl -Destination (Join-Path $work 'avl') -Recurse
$env:GNOHOME = Join-Path $work 'gno-home'

Push-Location -LiteralPath (Join-Path $work 'registry')
try {
  & $gno lint .
  if ($LASTEXITCODE) { throw 'Gno lint failed' }
  & $gno test -v .
  if ($LASTEXITCODE) { throw 'Gno tests failed' }
} finally { Pop-Location }
```

The local replay passed format, format check, lint, and all seven tests with
Gno v1.8.1-rc.1. The tests cover owner writes, a second account and
intermediary rejection, malformed paths, missing reads, target metadata
replacement, CSV and JSON escaping, duplicate targets, invalid flags, and
input and storage limits. Rejected writes leave stored state unchanged.
