package core

import (
	"context"
	"encoding/json"
	"testing"
)

func TestNativeFollowForceBypassesBackgroundAndClearsCache(t *testing.T) {
	dir := writeTestModule(t, `{
  "id": "followtest",
  "name": "FollowTest",
  "version": "1.0.0",
  "runtime": "js",
  "api": 1,
  "adult": false,
  "hosts": ["example.com"],
  "capabilities": ["seasons"]
}`, `
let seasonCalls = 0;
let detailCalls = 0;
function detail(sourceId) {
  const key = "detail:" + sourceId;
  const cached = host.cacheGet(key);
  if (cached !== null) return JSON.parse(cached);
  detailCalls++;
  const bg = host.catalogContext().background;
  const result = {
    drama: { id: "followtest:" + sourceId, source: "followtest", sourceId, title: "s1", desc: bg ? "bg" : "fg", totalEpisode: String(detailCalls) },
    chapters: Array.from({ length: detailCalls }, (_, i) => ({ id: "followtest:" + sourceId + ":" + (i + 1), source: "followtest", title: "第" + (i + 1) + "集", index: i + 1 })),
  };
  host.cacheSet(key, JSON.stringify(result), 60000);
  return result;
}
function seasons(sourceId) {
  const key = "seasons:" + sourceId;
  const cached = host.cacheGet(key);
  if (cached !== null) return JSON.parse(cached);
  seasonCalls++;
  const bg = host.catalogContext().background;
  const result = [
    { number: 1, drama: { id: "followtest:" + sourceId, source: "followtest", sourceId, title: "s1", totalEpisode: "10" } },
    { number: 2, drama: { id: "followtest:s2", source: "followtest", sourceId: "s2", title: (bg ? "bg" : "fg") + "-v" + seasonCalls, totalEpisode: "10" } },
  ];
  host.cacheSet(key, JSON.stringify(result), 60000);
  return result;
}
module.exports = { categories: () => [], catalogPage: () => ({ items: [], hasMore: false }), detail, seasons, resolveMedia: () => { throw new Error("unused"); } };
`)
	module, err := readModule(dir)
	if err != nil {
		t.Fatal(err)
	}
	jp := module.provider(&moduleTestHost{})
	Replace(module.descriptor(), func(Host) Provider { return jp })
	t.Cleanup(func() { Unregister("followtest") })
	engine := &nativeEngine{
		downloader: &Downloader{
			limiter: newRequestLimiter(3, 0),
		},
	}
	drama := LibraryDrama{ID: "followtest:s1", Source: "followtest", SourceID: "s1", Title: "s1"}

	first, err := engine.nativeFollowSeasons(context.Background(), drama, false)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(first)
	if got := string(raw); got == "" {
		t.Fatal("empty seasons")
	}
	var parsed struct {
		Items []nativeSeason `json:"items"`
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		t.Fatal(err)
	}
	if len(parsed.Items) != 2 || parsed.Items[1].Drama.Title != "bg-v1" {
		t.Fatalf("first seasons = %+v", parsed.Items)
	}

	cached, err := engine.nativeFollowSeasons(context.Background(), drama, false)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ = json.Marshal(cached)
	parsed.Items = nil
	_ = json.Unmarshal(raw, &parsed)
	if len(parsed.Items) != 2 || parsed.Items[1].Drama.Title != "bg-v1" {
		t.Fatalf("cached seasons = %+v", parsed.Items)
	}

	forced, err := engine.nativeFollowSeasons(context.Background(), drama, true)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ = json.Marshal(forced)
	parsed.Items = nil
	_ = json.Unmarshal(raw, &parsed)
	if len(parsed.Items) != 2 || parsed.Items[1].Drama.Title != "fg-v2" {
		t.Fatalf("forced seasons = %+v", parsed.Items)
	}

	detailBg, err := engine.nativeFollowCheck(context.Background(), drama, false)
	if err != nil {
		t.Fatal(err)
	}
	bgDrama := detailBg.(map[string]any)["drama"].(LibraryDrama)
	if bgDrama.Episodes != 1 || bgDrama.Description != "bg" {
		t.Fatalf("background detail = %+v", bgDrama)
	}

	detailCached, err := engine.nativeFollowCheck(context.Background(), drama, false)
	if err != nil {
		t.Fatal(err)
	}
	if got := detailCached.(map[string]any)["drama"].(LibraryDrama); got.Episodes != 1 || got.Description != "bg" {
		t.Fatalf("cached detail = %+v", got)
	}

	detailForced, err := engine.nativeFollowCheck(context.Background(), drama, true)
	if err != nil {
		t.Fatal(err)
	}
	if got := detailForced.(map[string]any)["drama"].(LibraryDrama); got.Episodes != 2 || got.Description != "fg" {
		t.Fatalf("forced detail = %+v", got)
	}
}
