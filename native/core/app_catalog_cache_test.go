package core

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func TestNativeCacheFileLimit(t *testing.T) {
	file := filepath.Join(t.TempDir(), "cache")
	if _, err := readNativeCacheFile(file, 4); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("missing file error %v", err)
	}
	if err := os.WriteFile(file, []byte("abcd"), 0600); err != nil {
		t.Fatal(err)
	}
	if data, err := readNativeCacheFile(file, 4); string(data) != "abcd" || err != nil {
		t.Fatalf("exact size %q, err %v", data, err)
	}
	if data, err := readNativeCacheFile(file, 3); data != nil || !errors.Is(err, errBodyTooLarge) {
		t.Fatalf("oversized cache %q, err %v", data, err)
	}
}

func TestTagSearchIncludesTrimmedCategoryItems(t *testing.T) {
	first := LibraryDrama{Source: "hongguo", ID: "hongguo:first"}
	tail := LibraryDrama{Source: "hongguo", ID: "hongguo:tail", Tags: []string{"逆袭"}}
	base := make([]LibraryDrama, nativeCatalogMaxItems+1)
	for i := range base {
		base[i] = LibraryDrama{Source: "hongguo", ID: "hongguo:" + strconv.Itoa(i)}
	}
	base[0], base[nativeCatalogMaxItems] = first, tail
	engine := &nativeEngine{catalogs: map[string][]LibraryDrama{
		"hongguo":              base,
		"hongguo|comic_series": {first, tail},
		"hongguo|short_play":   {tail},
		"other|short_play":     {{Source: "other", ID: "other:tail"}},
	}}
	trimNativeCatalogs(engine.catalogs)
	items := engine.nativeCached("hongguo", true).Items
	if len(items) != nativeCatalogMaxItems+1 || items[0].ID != first.ID || items[nativeCatalogMaxItems].ID != tail.ID {
		t.Fatalf("expected base plus one category-only drama, got %d items", len(items))
	}
	if got := len(engine.nativeCached("hongguo", false).Items); got != nativeCatalogMaxItems {
		t.Fatalf("ordinary catalog changed: got %d items", got)
	}
}

func TestCatalogSnapshotsKeepTheirOriginalMetadata(t *testing.T) {
	drama := LibraryDrama{ID: "demo:1", Source: "demo", Title: "原名", Cover: "first.jpg"}
	engine := &nativeEngine{
		directory: t.TempDir(), cacheDirectory: t.TempDir(), downloader: &Downloader{},
		catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{},
	}
	defer engine.cancelPendingCatalogFlush()
	result := nativeCatalogResult{Page: 1, Items: []LibraryDrama{drama}}
	if err := engine.saveCatalogCache("demo|recent", &result); err != nil {
		t.Fatal(err)
	}
	first := engine.snapshotCatalogDiskLocked()
	drama.Title = "新名"
	if err := engine.saveDetailMetadata(drama); err != nil {
		t.Fatal(err)
	}
	second := engine.snapshotCatalogDiskLocked()
	engine.saveCoverAddress(drama.ID, "second.jpg")
	for _, key := range []string{"demo", "demo|recent"} {
		old, middle := first.disk.Catalogs[key][0], second.disk.Catalogs[key][0]
		current, ok := engine.lookupDramaLocked(key, drama.ID)
		if !ok || old.Title != "原名" || middle.Title != "新名" || old.Cover != "first.jpg" ||
			middle.Cover != "first.jpg" || current.Title != "新名" || current.Cover != "second.jpg" {
			t.Fatalf("%s: old=%+v middle=%+v current=%+v", key, old, middle, current)
		}
	}
	if result.Items[0].Title != "原名" || result.Items[0].Cover != "first.jpg" {
		t.Fatal("earlier response was mutated")
	}
}

func TestCatalogFirstPageRetainsOrderAndMergesMetadata(t *testing.T) {
	previous := []LibraryDrama{
		{ID: "demo:a", Title: "甲"},
		{ID: "demo:b", Title: "乙", Category: "成长", Tags: []string{"都市"}},
		{ID: "demo:c", Title: "丙"},
	}
	page := []LibraryDrama{{ID: "demo:b", Title: "乙二", Category: "短剧"}, {ID: "demo:d", Title: "丁"}}
	items := refreshNativeCatalog(previous, page)
	if len(items) != 4 || items[0].Title != "乙二" || items[0].Category != "成长" || len(items[0].Tags) != 1 ||
		items[1].Title != "丁" || items[1].MetadataSchema != 1 || items[2].Title != "甲" || items[3].Title != "丙" {
		t.Fatalf("unexpected refresh: %+v", items)
	}
	if previous[1].Title != "乙" || page[0].Category != "短剧" {
		t.Fatal("refresh changed the input")
	}
}

func TestCatalogFreshOnlySkipsExpiredOrFailedCache(t *testing.T) {
	engine := &nativeEngine{
		catalogs:      map[string][]LibraryDrama{"demo": {{ID: "demo:a"}}},
		catalogStates: map[string]nativeCatalogState{},
	}
	for _, state := range []nativeCatalogState{
		{}, {UpdatedAt: time.Now().Add(-nativeCatalogTTL)},
		{UpdatedAt: time.Now().Add(time.Hour)}, {UpdatedAt: time.Now(), Warning: "incomplete"},
	} {
		engine.catalogStates["demo"] = state
		if cached := engine.readCatalogCache("demo", false, true); cached.Fresh || len(cached.Items) != 0 {
			t.Fatal("stale data returned by fresh-only read")
		}
		if cached := engine.nativeCached("demo", false); cached.Fresh || len(cached.Items) != 1 {
			t.Fatal("stale fallback lost")
		}
	}
	engine.catalogStates["demo"] = nativeCatalogState{UpdatedAt: time.Now()}
	if !engine.readCatalogCache("demo", false, true).Fresh {
		t.Fatal("fresh catalog not used")
	}
	engine.catalogSaveError = errors.New("write failed")
	if engine.readCatalogCache("demo", false, true).Fresh || engine.nativeCached("demo", false).Warning == "" {
		t.Fatal("save error ignored")
	}
}
