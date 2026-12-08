# Typeglass Realm Catalog

Module path `gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0`.
The catalog starts empty. The namespace owner can call
`AddEntry(realmPath, description)`, `UpdateEntry(realmPath, description)`,
and `RemoveEntry(realmPath)` through direct user calls. Add rejects duplicate
paths. Update and remove require an existing entry.

The catalog holds at most 64 entries. Each key is a canonical `gno.land/r/`
path of up to 240 bytes. Path segments begin with an ASCII lowercase letter,
followed by lowercase letters or digits with single internal underscores or
hyphens. Test and filetest suffixes are reserved. Descriptions use at most
256 UTF-8 bytes and must contain nonblank printable text on a single line.
Entries are owner-curated references. Consumers can check live package status
on the same network before using a catalog entry.

## Public reads

- `Count() int64` gives the current number of entries, including `0` for a
  new catalog. A Typeglass-generated client decodes it as a `bigint`.
- `Render("")` displays an empty-state message or a Markdown list with links
  and descriptions, ordered by realm path.
- `Render("api/entries")` returns the same entries as a v1 JSON envelope.
  The default limit is 20 and `limit` accepts integers from 1 to 100. Pass
  `next` as the `cursor` query option with the next request. The cursor is
  an opaque key boundary in the current catalog. The next page starts
  strictly after that boundary, even if the owner has removed the entry.

An empty catalog or a cursor beyond the last entry returns
`{"v":1,"data":[],"next":null}`. A populated final page can look like this.

```json
{"v":1,"data":[{"realm":"gno.land/r/demo/a","description":"Example realm"}],"next":null}
```

Invalid API requests return an envelope with an error string in `data` and
`next: null`, for example
`{"v":1,"data":"invalid API page limit","next":null}`.

## Draft registry manifest

The following PowerShell array contains the seven raw string arguments in the
deployed registry's `Publish` order. `Update` uses the same order. The VM
supplies `cur`. The CSV rows are joined with a literal line feed.
[Registry write contract](../registry/README.md#publish-and-update)

```powershell
$catalogManifestArgs = @(
  'gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0'
  'An owner-curated catalog of Gno realms with public Markdown and paginated JSON views.'
  ''
  'mutates-state'
  'AddEntry.description=text,UpdateEntry.description=text'
  (@(
    'AddEntry,Add a realm to the catalog.'
    'AddEntry.realmPath,Canonical path of the realm to add.'
    'AddEntry.description,Brief printable description of the realm.'
    'UpdateEntry,Replace the description for an existing realm.'
    'UpdateEntry.realmPath,Canonical path of an existing catalog entry.'
    'UpdateEntry.description,New printable description of the realm.'
    'RemoveEntry,Remove a realm from the catalog.'
    'RemoveEntry.realmPath,Canonical path of the realm to remove.'
    'Count,Return the number of catalog entries as an int64.'
    'Render,Read the public Markdown view or paginated JSON.'
    'Render.path,Empty for Markdown or api/entries for JSON.'
  ) -join [char]10)
  'AddEntry=admin-only|grows-storage,UpdateEntry=admin-only|grows-storage,RemoveEntry=admin-only'
)
```

## Windows verification

Run from the repository root with the pinned Windows installation. The local
workspace resolves the live `apijson/v0` import path to the checkout's
sources and resolves AVL from the pinned Gno checkout.
[Windows Gno toolchain](../../../docs/verification/windows-gno-toolchain.md)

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

$catalog = (Resolve-Path -LiteralPath 'gno/r/catalog').Path
$apijson = (Resolve-Path -LiteralPath 'gno/p/apijson').Path
Push-Location -LiteralPath $catalog
try {
  & $gno fmt -imports=false -w . filetests/z_render_filetest.gno
  if ($LASTEXITCODE) { throw 'Gno format failed' }
  & $gno fmt -imports=false -diff . filetests/z_render_filetest.gno
  if ($LASTEXITCODE) { throw 'Gno format check failed' }
} finally { Pop-Location }

$work = Join-Path $env:TEMP ('typeglass-catalog-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
New-Item -ItemType File -Path (Join-Path $work 'gnowork.toml') | Out-Null
Copy-Item -LiteralPath $catalog -Destination (Join-Path $work 'catalog') -Recurse
Copy-Item -LiteralPath $apijson -Destination (Join-Path $work 'apijson') -Recurse
$avl = Join-Path $env:GNOROOT 'examples/gno.land/p/nt/avl'
Copy-Item -LiteralPath (Join-Path $avl 'v0') -Destination (Join-Path $work 'avl') -Recurse
Copy-Item -LiteralPath (Join-Path $avl 'rotree/v0') -Destination (Join-Path $work 'rotree') -Recurse
$env:GNOHOME = Join-Path $work 'gno-home'

Push-Location -LiteralPath (Join-Path $work 'catalog')
try {
  & $gno lint .
  if ($LASTEXITCODE) { throw 'Gno lint failed' }
  & $gno test -v .
  if ($LASTEXITCODE) { throw 'Gno tests failed' }
} finally { Pop-Location }
```

The pinned Windows replay passed format, format check, lint, four unit
tests, and the Render filetest. The filetest imports the catalog module and
checks both Render paths before and after owner writes. A local registry
smoke test accepted the draft arguments and returned the catalog metadata.
