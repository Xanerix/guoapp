package core

import (
	"strconv"
	"testing"
)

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
