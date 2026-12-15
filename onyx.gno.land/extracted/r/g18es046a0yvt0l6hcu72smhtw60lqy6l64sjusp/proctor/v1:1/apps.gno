package proctor

import (
	"chain"
	"strings"
	"time"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/guard/v1"
	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/scope/v1"
	"gno.land/r/sys/users"
)

// RegisterApp adds an app to the registry. realms and scopeList are comma-separated,
// because MsgCall cannot pass slices. The app is Verified when the caller controls the
// namespace of every realm listed.
func RegisterApp(cur realm, slug, name, url, description, realms, scopeList string) {
	guard.MasterOnly()
	caller := cur.Previous().Address()
	if !validSlug(slug) {
		panic(ErrBadSlug)
	}
	if apps.Has(slug) {
		panic(ErrSlugTaken)
	}
	app := buildApp(caller, slug, name, url, description, realms, scopeList)
	app.CreatedAt = time.Now().Unix()
	app.UpdatedAt = app.CreatedAt
	apps.Set(slug, app)
	appsByOwner.Set(caller.String()+"|"+slug, true)
	counters.Apps++
	chain.Emit("AppRegistered", "by", caller.String(), "slug", slug, "verified", boolText(app.Verified))
}

// UpdateApp replaces an app's details. Owner only. Verified is worked out again.
func UpdateApp(cur realm, slug, name, url, description, realms, scopeList string) {
	guard.MasterOnly()
	caller := cur.Previous().Address()
	old := mustApp(slug)
	if old.Owner != caller {
		panic(ErrNotOwner)
	}
	app := buildApp(caller, slug, name, url, description, realms, scopeList)
	app.CreatedAt = old.CreatedAt
	app.UpdatedAt = time.Now().Unix()
	apps.Set(slug, app)
	chain.Emit("AppUpdated", "by", caller.String(), "slug", slug, "verified", boolText(app.Verified))
}

// RemoveApp deletes an app. Its owner or the admin.
func RemoveApp(cur realm, slug string) {
	guard.MasterOnly()
	caller := cur.Previous().Address()
	app := mustApp(slug)
	if app.Owner != caller && (admin == "" || caller != admin) {
		panic(ErrNotOwner)
	}
	apps.Remove(slug)
	appsByOwner.Remove(app.Owner.String() + "|" + slug)
	counters.Apps--
	chain.Emit("AppRemoved", "by", caller.String(), "slug", slug)
}

func buildApp(owner address, slug, name, url, description, realms, scopeList string) *App {
	if n := runeLen(name); n < 1 || n > 64 {
		panic(ErrBadName)
	}
	if !validURL(url) {
		panic(ErrBadURL)
	}
	if runeLen(description) > 280 {
		panic(ErrBadDescription)
	}
	realmList := splitList(realms)
	if len(realmList) == 0 || len(realmList) > MaxListItems {
		panic(ErrBadRealms)
	}
	for _, p := range realmList {
		if !validRealmPath(p) {
			panic(ErrBadRealms)
		}
	}
	entries := splitList(scopeList)
	if len(entries) > MaxListItems {
		panic(ErrBadScope + "too many")
	}
	for _, e := range entries {
		if _, err := scope.Parse(e); err != nil {
			panic(ErrBadScope + err.Error())
		}
	}
	return &App{
		Slug:        slug,
		Name:        name,
		URL:         url,
		Description: description,
		Owner:       owner,
		Realms:      realmList,
		Scope:       entries,
		Verified:    ownsAll(owner, realmList),
	}
}

// ownsAll reports whether owner controls the namespace of every path: its own address, or a
// username that resolves to it in r/sys/users.
func ownsAll(owner address, paths []string) bool {
	for _, p := range paths {
		ns := strings.Split(strings.TrimPrefix(p, "gno.land/r/"), "/")[0]
		if ns == owner.String() {
			continue
		}
		data, isCurrent := users.ResolveName(ns)
		if data == nil || !isCurrent || data.IsDeleted() || data.Addr() != owner {
			return false
		}
	}
	return true
}

func mustApp(slug string) *App {
	v := apps.Get(slug)
	if v == nil {
		panic(ErrNoApp)
	}
	return v.(*App)
}

func copyApp(a *App) App {
	c := *a
	c.Realms = append([]string{}, a.Realms...)
	c.Scope = append([]string{}, a.Scope...)
	return c
}

func boolText(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// GetApp returns the app with this slug, or an empty App.
func GetApp(slug string) App {
	if v := apps.Get(slug); v != nil {
		return copyApp(v.(*App))
	}
	return App{}
}

// AppSummary returns an app's public details as one line of JSON, for clients that cannot
// decode Gno structs, such as the Grant page:
//
//	{"name":"…","url":"…","verified":true,"realms":["…"],"scope":["…"]}
//
// It returns "" when no app has this slug.
func AppSummary(slug string) string {
	v := apps.Get(slug)
	if v == nil {
		return ""
	}
	a := v.(*App)
	return "{\"name\":" + jsonString(a.Name) +
		",\"url\":" + jsonString(a.URL) +
		",\"verified\":" + boolText(a.Verified) +
		",\"realms\":" + jsonList(a.Realms) +
		",\"scope\":" + jsonList(a.Scope) + "}"
}

// ListApps lists apps by slug. limit is capped at 50.
func ListApps(offset, limit int) []App {
	if limit > 50 {
		limit = 50
	}
	out := []App{}
	if offset < 0 || limit <= 0 {
		return out
	}
	apps.IterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, copyApp(v.(*App)))
		return false
	})
	return out
}

// AppsByOwner lists the apps owner registered.
func AppsByOwner(owner address) []App {
	out := []App{}
	prefix := owner.String() + "|"
	appsByOwner.Iterate(prefix, prefix+"~", func(key string, _ any) bool {
		if v := apps.Get(strings.TrimPrefix(key, prefix)); v != nil {
			out = append(out, copyApp(v.(*App)))
		}
		return false
	})
	return out
}
