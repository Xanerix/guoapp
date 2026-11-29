package core

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

type danmakuTestProvider struct {
	registryTestProvider
	calls   int
	fail    bool
	batches func(startMS, durationMS int64) DanmakuPage
}

func (p *danmakuTestProvider) DanmakuIDs(task Task) (string, string, bool) {
	if task.Chapter.ID == "" {
		return "", "", false
	}
	return "series-" + task.DramaID, "video-" + task.Chapter.ID, true
}

func (p *danmakuTestProvider) Danmaku(_ context.Context, _, _ string, startMS, durationMS int64) (DanmakuPage, error) {
	p.calls++
	if p.fail {
		return DanmakuPage{}, errors.New("network unavailable")
	}
	return p.batches(startMS, durationMS), nil
}

func newDanmakuTestEngine(t *testing.T, source string, provider *danmakuTestProvider) (*nativeEngine, *nativeDownloadRecord) {
	t.Helper()
	descriptor := SourceDescriptor{ID: source, Name: "测试源"}
	provider.descriptor = descriptor
	provider.provided = map[reflect.Type]bool{reflect.TypeFor[DanmakuProvider](): true}
	Register(descriptor, func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(source) })

	root := t.TempDir()
	dramaID := source + ":100"
	jobID := nativeDownloadID(dramaID, 1)
	output := "测试剧/第1集.mp4"
	videoPath := filepath.Join(root, filepath.FromSlash(output))
	if err := os.MkdirAll(filepath.Dir(videoPath), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(videoPath, []byte("mp4data"), 0600); err != nil {
		t.Fatal(err)
	}
	record := &nativeDownloadRecord{
		nativeDownloadJob: nativeDownloadJob{
			ID:         jobID,
			Drama:      LibraryDrama{ID: dramaID, Source: source, Title: "测试剧"},
			Chapter:    Chapter{ID: "ep1", Source: source, Title: "第1集"},
			Index:      1,
			State:      "completed",
			Bytes:      7,
			Total:      7,
			Progress:   1,
			Created:    1,
			DurationMS: 65000,
		},
		Output: output,
	}
	engine := &nativeEngine{
		downloader: &Downloader{},
	}
	engine.downloads = &nativeDownloads{
		root:       root,
		engine:     engine,
		jobs:       map[string]*nativeDownloadRecord{jobID: record},
		active:     map[string]context.CancelFunc{},
		converting: map[string]bool{},
	}
	return engine, record
}

func TestCacheDownloadDanmakuAndOfflinePlayback(t *testing.T) {
	version := 1
	provider := &danmakuTestProvider{
		batches: func(startMS, durationMS int64) DanmakuPage {
			next := min(startMS+30000, durationMS)
			return DanmakuPage{
				EpisodeID: "video-ep1",
				StartMS:   startMS,
				NextMS:    next,
				Items: []DanmakuItem{
					{ID: fmt.Sprintf("v%d-%d-a", version, startMS), Text: fmt.Sprintf("v%d-%d", version, startMS), TimeMS: startMS + 500},
					{ID: fmt.Sprintf("v%d-%d-a", version, startMS), Text: "重复ID", TimeMS: startMS + 600},
				},
			}
		},
	}
	engine, record := newDanmakuTestEngine(t, "danmakucachetest", provider)
	ctx := context.Background()

	result, err := engine.cacheDownloadDanmaku(ctx, record.ID, 0)
	if err != nil {
		t.Fatalf("cacheDownloadDanmaku failed: %v", err)
	}
	if result["count"] != 3 || result["cached"] != true {
		t.Fatalf("unexpected cache result: %#v", result)
	}
	if !record.DanmakuCached || record.DanmakuCount != 3 {
		t.Fatalf("record not updated: cached=%v count=%d", record.DanmakuCached, record.DanmakuCount)
	}

	plan, found, err := engine.downloads.localPlan(record.Drama.ID, 1)
	if err != nil || !found {
		t.Fatalf("localPlan failed: found=%v err=%v", found, err)
	}
	plan = engine.attachLocalPlayback(ctx, plan, record.Drama.ID, 1)
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	if !plan.DanmakuLocal || plan.DanmakuID != "video-ep1" || plan.Session == "" {
		t.Fatalf("unexpected local plan: %+v", plan)
	}

	callsBefore := provider.calls
	provider.fail = true
	page, err := engine.nativeDanmaku(ctx, nativeInput{
		PlaybackSession: plan.Session,
		StartMS:         0,
		DurationMS:      65000,
	})
	if err != nil {
		t.Fatalf("offline nativeDanmaku failed: %v", err)
	}
	if provider.calls != callsBefore {
		t.Fatalf("offline danmaku hit network: before=%d after=%d", callsBefore, provider.calls)
	}
	if len(page.Items) != 1 || page.Items[0].Text != "v1-0" || page.NextMS != 30000 {
		t.Fatalf("unexpected offline page: %+v", page)
	}

	provider.fail = false
	version = 2
	if _, err := engine.cacheDownloadDanmaku(ctx, record.ID, 0); err != nil {
		t.Fatalf("overwrite cacheDownloadDanmaku failed: %v", err)
	}
	updated, err := engine.nativeDanmaku(ctx, nativeInput{
		PlaybackSession: plan.Session,
		StartMS:         30000,
		DurationMS:      65000,
	})
	if err != nil || len(updated.Items) != 1 || updated.Items[0].Text != "v2-30000" {
		t.Fatalf("overwrite did not take effect: page=%+v err=%v", updated, err)
	}

	if err := engine.downloads.removeFiles(*record); err != nil {
		t.Fatalf("removeFiles failed: %v", err)
	}
	if _, err := os.Stat(engine.downloads.danmakuFile(record.ID)); !os.IsNotExist(err) {
		t.Fatalf("danmaku cache file survived removeFiles: %v", err)
	}
}

func TestLocalPlaybackFallsBackToOnlineDanmaku(t *testing.T) {
	provider := &danmakuTestProvider{
		batches: func(startMS, durationMS int64) DanmakuPage {
			return DanmakuPage{
				EpisodeID: "video-ep1",
				StartMS:   startMS,
				NextMS:    min(startMS+30000, durationMS),
				Items:     []DanmakuItem{{ID: "online-1", Text: "在线弹幕", TimeMS: startMS + 1000}},
			}
		},
	}
	engine, record := newDanmakuTestEngine(t, "danmakufallbacktest", provider)
	ctx := context.Background()

	plan, found, err := engine.downloads.localPlan(record.Drama.ID, 1)
	if err != nil || !found {
		t.Fatalf("localPlan failed: found=%v err=%v", found, err)
	}
	plan = engine.attachLocalPlayback(ctx, plan, record.Drama.ID, 1)
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	if plan.DanmakuLocal || plan.DanmakuID != "video-ep1" || plan.Session == "" {
		t.Fatalf("unexpected fallback local plan: %+v", plan)
	}

	page, err := engine.nativeDanmaku(ctx, nativeInput{
		PlaybackSession: plan.Session,
		StartMS:         0,
		DurationMS:      65000,
	})
	if err != nil {
		t.Fatalf("online fallback failed: %v", err)
	}
	if provider.calls != 1 || len(page.Items) != 1 || page.Items[0].Text != "在线弹幕" {
		t.Fatalf("unexpected fallback page: calls=%d page=%+v", provider.calls, page)
	}
}

func TestSliceOfflineDanmakuSplitsDenseWindow(t *testing.T) {
	items := make([]DanmakuItem, 110)
	for i := range items {
		items[i] = DanmakuItem{
			ID:     fmt.Sprintf("id-%d", i),
			Text:   fmt.Sprintf("text-%d", i),
			TimeMS: int64(i * 100),
		}
	}
	cached := nativeOfflineDanmaku{
		Version:    1,
		EpisodeID:  "ep-dense",
		DurationMS: 60000,
		Items:      items,
	}
	first := sliceOfflineDanmaku(cached, "ep-dense", 0, 60000)
	if len(first.Items) != danmakuPageLimit || first.NextMS != 9000 {
		t.Fatalf("unexpected first dense slice: len=%d next=%d", len(first.Items), first.NextMS)
	}
	second := sliceOfflineDanmaku(cached, "ep-dense", first.NextMS, 60000)
	if len(second.Items) != 20 || second.NextMS != 39000 {
		t.Fatalf("unexpected second dense slice: len=%d next=%d", len(second.Items), second.NextMS)
	}
}
