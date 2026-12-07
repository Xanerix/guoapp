package core

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"
)

func newTestDownloadManager(t *testing.T, source string) *nativeDownloads {
	t.Helper()
	descriptor := SourceDescriptor{ID: source, Name: "测试源"}
	Register(descriptor, func(Host) Provider {
		return &registryTestProvider{descriptor: descriptor}
	})
	t.Cleanup(func() { Unregister(source) })

	root := t.TempDir()
	manager := &nativeDownloads{
		root:        root,
		jobs:        map[string]*nativeDownloadRecord{},
		active:      map[string]context.CancelFunc{},
		converting:  map[string]bool{},
		concurrency: 1,
		resolve: func(ctx context.Context, _ nativeDownloadJob) (ProviderMedia, error) {
			<-ctx.Done()
			return ProviderMedia{}, ctx.Err()
		},
	}
	t.Cleanup(func() {
		manager.mu.Lock()
		manager.moving = true
		for _, cancel := range manager.active {
			cancel()
		}
		manager.mu.Unlock()
		manager.workers.Wait()
	})
	return manager
}

func testDownloadDrama(source, id string) LibraryDrama {
	vip := false
	return LibraryDrama{
		MetadataSchema: 1,
		ID:             source + ":" + id,
		Source:         source,
		SourceID:       id,
		Title:          "测试短剧-" + id,
		Description:    strings.Repeat("这是一段较长的短剧简介用于验证剧集元数据去重效果。", 12),
		Cover:          "https://example.com/covers/" + id + ".jpg",
		Episodes:       100,
		Category:       "都市",
		VIP:            &vip,
		Heat:           "98万",
		Views:          "1200万",
		OnlineDate:     "2026-01-01",
		Score:          "9.2",
		Tags:           []string{"甜宠", "反转", "都市"},
		ReleaseStatus:  "completed",
		Badge:          "热播",
	}
}

func testDownloadChapter(source, id string, ep int) Chapter {
	return Chapter{
		ID:             source + ":" + id,
		Source:         source,
		Title:          "第" + strconv.Itoa(ep) + "集",
		CurrentEpisode: json.RawMessage(strconv.Itoa(ep)),
	}
}

func TestDownloadCompletedRecordsDoNotBlockEnqueue(t *testing.T) {
	source := "dl-completed-limit-test"
	manager := newTestDownloadManager(t, source)

	for dramaIdx := 1; dramaIdx <= 52; dramaIdx++ {
		drama := testDownloadDrama(source, string(rune('a'+dramaIdx/26))+string(rune('a'+dramaIdx%26)))
		for ep := 1; ep <= 100; ep++ {
			id := nativeDownloadID(drama.ID, ep)
			manager.jobs[id] = &nativeDownloadRecord{
				nativeDownloadJob: nativeDownloadJob{
					ID:            id,
					Drama:         drama,
					Chapter:       testDownloadChapter(source, "ch", ep),
					Index:         ep,
					Quality:       1080,
					ActualQuality: 1080,
					State:         "completed",
					Bytes:         1024,
					Total:         1024,
					Progress:      1,
					Created:       int64(dramaIdx*1000 + ep),
				},
				Output: drama.Title + "/" + nativeDownloadEpisodeFile(ep),
			}
		}
	}

	nextDrama := testDownloadDrama(source, "new-drama")
	added, err := manager.enqueueContext(context.Background(), nativeInput{
		Drama:   nextDrama,
		Quality: 1080,
		Entries: []nativeDownloadEpisode{
			{Index: 1, Chapter: testDownloadChapter(source, "n1", 1)},
			{Index: 2, Chapter: testDownloadChapter(source, "n2", 2)},
		},
	})
	if err != nil {
		t.Fatalf("已完成记录超过 5000 时应允许继续入队，实际报错: %v", err)
	}
	if added != 2 {
		t.Fatalf("added = %d, want 2", added)
	}
}

func TestDownloadPendingLimitStillEnforced(t *testing.T) {
	source := "dl-pending-limit-test"
	manager := newTestDownloadManager(t, source)

	drama := testDownloadDrama(source, "pending-drama")
	for ep := 1; ep <= nativeDownloadMaxPending; ep++ {
		id := nativeDownloadID(drama.ID, ep)
		state := "paused"
		if ep == 1 {
			state = "failed"
		}
		manager.jobs[id] = &nativeDownloadRecord{
			nativeDownloadJob: nativeDownloadJob{
				ID:      id,
				Drama:   drama,
				Chapter: testDownloadChapter(source, "p", ep),
				Index:   ep,
				Quality: 720,
				State:   state,
				Created: int64(ep),
			},
		}
	}

	completedID := nativeDownloadID(drama.ID, nativeDownloadMaxPending+1)
	manager.jobs[completedID] = &nativeDownloadRecord{
		nativeDownloadJob: nativeDownloadJob{
			ID:      completedID,
			Drama:   drama,
			Chapter: testDownloadChapter(source, "c", nativeDownloadMaxPending+1),
			Index:   nativeDownloadMaxPending + 1,
			Quality: 720,
			State:   "completed",
			Created: int64(nativeDownloadMaxPending + 1),
		},
		Output: drama.Title + "/" + nativeDownloadEpisodeFile(nativeDownloadMaxPending+1),
	}

	extraDrama := testDownloadDrama(source, "extra")
	if _, err := manager.enqueueContext(context.Background(), nativeInput{
		Drama:   extraDrama,
		Quality: 720,
		Entries: []nativeDownloadEpisode{{Index: 1, Chapter: testDownloadChapter(source, "e1", 1)}},
	}); err == nil {
		t.Fatal("未完成任务达到上限时应拒绝新增任务")
	}

	if _, err := manager.enqueueContext(context.Background(), nativeInput{
		Drama:   drama,
		Quality: 720,
		Force:   true,
		Entries: []nativeDownloadEpisode{{Index: nativeDownloadMaxPending + 1, Chapter: testDownloadChapter(source, "c", nativeDownloadMaxPending+1)}},
	}); err == nil {
		t.Fatal("未完成任务达到上限时，失效的已完成任务不应再加入队列")
	}

	repaired, err := manager.enqueueContext(context.Background(), nativeInput{
		Drama:   drama,
		Quality: 720,
		Force:   true,
		Entries: []nativeDownloadEpisode{{Index: 1, Chapter: testDownloadChapter(source, "p", 1)}},
	})
	if err != nil {
		t.Fatalf("已有失败任务重试不应重复占用未完成配额，实际报错: %v", err)
	}
	if repaired != 1 {
		t.Fatalf("repaired = %d, want 1", repaired)
	}
}

func TestDownloadIndexDeduplicatesDramaAndRoundTrips(t *testing.T) {
	source := "dl-v2-roundtrip-test"
	manager := newTestDownloadManager(t, source)

	drama := testDownloadDrama(source, "series-1")
	legacySlice := make([]nativeDownloadRecord, 0, 100)
	for ep := 1; ep <= 100; ep++ {
		id := nativeDownloadID(drama.ID, ep)
		rec := &nativeDownloadRecord{
			nativeDownloadJob: nativeDownloadJob{
				ID:            id,
				Drama:         drama,
				Chapter:       testDownloadChapter(source, "ep", ep),
				Index:         ep,
				Quality:       1080,
				ActualQuality: 720,
				State:         "completed",
				Archived:      ep%2 == 0,
				Folder:        source + "/" + id,
				Bytes:         int64(ep * 2048),
				Total:         int64(ep * 2048),
				Progress:      1,
				Created:       int64(1700000000000 + ep),
				Revision:      2,
				DurationMS:    90000,
				DanmakuCached: true,
				DanmakuCount:  42,
			},
			Output: source + "/" + drama.Title + "/" + nativeDownloadEpisodeFile(ep),
		}
		manager.jobs[id] = rec
		legacySlice = append(legacySlice, *rec)
	}

	if err := manager.saveLocked(); err != nil {
		t.Fatalf("saveLocked 失败: %v", err)
	}

	compactBytes, err := os.ReadFile(filepath.Join(manager.root, "index.json"))
	if err != nil {
		t.Fatal(err)
	}
	legacyBytes, err := json.Marshal(legacySlice)
	if err != nil {
		t.Fatal(err)
	}
	if len(compactBytes) >= len(legacyBytes)/2 {
		t.Fatalf("去重后索引应明显小于旧版平铺格式: compact=%d, legacy=%d", len(compactBytes), len(legacyBytes))
	}

	var parsed struct {
		Version int                     `json:"version"`
		Dramas  map[string]LibraryDrama `json:"dramas"`
		Records []map[string]any        `json:"records"`
	}
	if err := json.Unmarshal(compactBytes, &parsed); err != nil {
		t.Fatalf("新版索引应为合法 JSON 对象: %v", err)
	}
	if parsed.Version != nativeDownloadIndexVersion || len(parsed.Dramas) != 1 || len(parsed.Records) != 100 {
		t.Fatalf("version=%d dramas=%d records=%d", parsed.Version, len(parsed.Dramas), len(parsed.Records))
	}
	if _, hasEmbeddedDrama := parsed.Records[0]["drama"]; hasEmbeddedDrama {
		t.Fatal("新版索引 records 条目不应重复序列化 drama 字段")
	}

	reloaded := &nativeDownloads{
		root:       manager.root,
		jobs:       map[string]*nativeDownloadRecord{},
		active:     map[string]context.CancelFunc{},
		converting: map[string]bool{},
	}
	if err := reloaded.load(); err != nil {
		t.Fatalf("load 失败: %v", err)
	}
	if len(reloaded.jobs) != len(manager.jobs) {
		t.Fatalf("reloaded len = %d, want %d", len(reloaded.jobs), len(manager.jobs))
	}
	for id, want := range manager.jobs {
		got := reloaded.jobs[id]
		if got == nil {
			t.Fatalf("缺少记录 %s", id)
		}
		if !reflect.DeepEqual(*got, *want) {
			t.Fatalf("记录 %s 往返不一致:\ngot:  %+v\nwant: %+v", id, *got, *want)
		}
	}
}

func TestDownloadIndexLoadsLegacyArrayAndUpgrades(t *testing.T) {
	source := "dl-legacy-upgrade-test"
	manager := newTestDownloadManager(t, source)

	drama := testDownloadDrama(source, "legacy-1")
	id1 := nativeDownloadID(drama.ID, 1)
	id2 := nativeDownloadID(drama.ID, 2)
	legacy := []*nativeDownloadRecord{
		{
			nativeDownloadJob: nativeDownloadJob{
				ID:       id1,
				Drama:    drama,
				Chapter:  testDownloadChapter(source, "1", 1),
				Index:    1,
				Quality:  720,
				State:    "completed",
				Bytes:    4096,
				Total:    4096,
				Progress: 1,
				Created:  100,
			},
			Output: drama.Title + "/" + nativeDownloadEpisodeFile(1),
		},
		{
			nativeDownloadJob: nativeDownloadJob{
				ID:      id2,
				Drama:   drama,
				Chapter: testDownloadChapter(source, "2", 2),
				Index:   2,
				Quality: 720,
				State:   "downloading",
				Created: 200,
			},
		},
	}
	raw, err := json.Marshal(legacy)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(manager.root, "index.json"), raw, 0600); err != nil {
		t.Fatal(err)
	}

	if err := manager.load(); err != nil {
		t.Fatalf("加载旧版数组索引失败: %v", err)
	}
	if len(manager.jobs) != 2 {
		t.Fatalf("len(jobs) = %d, want 2", len(manager.jobs))
	}
	if manager.jobs[id2].State != "paused" {
		t.Fatalf("旧版 downloading 状态加载后应转为 paused，实际为 %s", manager.jobs[id2].State)
	}

	if err := manager.saveLocked(); err != nil {
		t.Fatalf("升级保存失败: %v", err)
	}
	upgraded, err := os.ReadFile(filepath.Join(manager.root, "index.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(upgraded) == 0 || upgraded[0] != '{' {
		t.Fatalf("保存后应升级为新版对象格式，实际开头: %q", string(upgraded[:min(20, len(upgraded))]))
	}
}

func TestDownloadIndexRejectsInvalidPayloads(t *testing.T) {
	cases := []string{
		"",
		"null",
		"{}",
		`{"version":1,"dramas":{},"records":[]}`,
		`{"version":99,"dramas":{},"records":[]}`,
		`{"version":2,"dramas":{}}`,
		`{"version":2,"dramas":{},"records":[{"id":"a","dramaId":"missing","index":1,"state":"completed"}]}`,
		`{"version":2,"dramas":{"s:1":{"id":"s:2"}},"records":[{"id":"a","dramaId":"s:1","index":1,"state":"completed"}]}`,
	}
	for _, payload := range cases {
		if _, err := decodeNativeDownloadIndex([]byte(payload)); err == nil {
			t.Errorf("无效索引应被拒绝: %s", payload)
		}
	}
}

func TestNativeDownloadsInUseSupportsV2AndLegacyIndex(t *testing.T) {
	emptyDir := t.TempDir()
	if nativeDownloadsInUse(emptyDir) {
		t.Fatal("无 index.json 的空目录不应判为使用中")
	}

	writeIndex := func(content string) string {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "index.json"), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
		return dir
	}

	if nativeDownloadsInUse(writeIndex(`[]`)) {
		t.Fatal("旧版空数组索引不应判为使用中")
	}
	if nativeDownloadsInUse(writeIndex(`{"version":2,"dramas":{},"records":[]}`)) {
		t.Fatal("新版空索引不应判为使用中")
	}
	if !nativeDownloadsInUse(writeIndex(`[{"id":"x"}]`)) {
		t.Fatal("旧版非空索引应判为使用中")
	}
	if !nativeDownloadsInUse(writeIndex(`{"version":2,"dramas":{"s:1":{"id":"s:1"}},"records":[{"id":"a","dramaId":"s:1"}]}`)) {
		t.Fatal("新版非空索引应判为使用中")
	}
	if !nativeDownloadsInUse(writeIndex(`x`)) {
		t.Fatal("损坏的索引文件应保守判为使用中")
	}
}

func TestDownloadSnapshotSinceCache(t *testing.T) {
	source := "dl-snapshot-cache-test"
	manager := newTestDownloadManager(t, source)

	drama := testDownloadDrama(source, "cache-drama")
	added, err := manager.enqueueContext(context.Background(), nativeInput{
		Drama:   drama,
		Quality: 1080,
		Entries: []nativeDownloadEpisode{
			{Index: 1, Chapter: testDownloadChapter(source, "ep1", 1)},
		},
	})
	if err != nil || added != 1 {
		t.Fatalf("enqueue failed: added=%d err=%v", added, err)
	}
	id := nativeDownloadID(drama.ID, 1)

	first, err := manager.snapshotSince("")
	if err != nil {
		t.Fatal(err)
	}
	fp1, ok := first["fingerprint"].(string)
	if !ok || fp1 == "" {
		t.Fatalf("missing fingerprint: %+v", first)
	}
	raw1, ok := first["jobs"].(json.RawMessage)
	if !ok || len(raw1) == 0 {
		t.Fatalf("expected jobs payload on first snapshot: %+v", first)
	}

	unchanged, err := manager.snapshotSince(fp1)
	if err != nil {
		t.Fatal(err)
	}
	if _, hasJobs := unchanged["jobs"]; hasJobs {
		t.Fatalf("unchanged snapshot should omit jobs: %+v", unchanged)
	}
	if unchanged["fingerprint"] != fp1 {
		t.Fatalf("fingerprint=%v want %s", unchanged["fingerprint"], fp1)
	}

	fullCached, err := manager.snapshotSince("other")
	if err != nil {
		t.Fatal(err)
	}
	rawCached, ok := fullCached["jobs"].(json.RawMessage)
	if !ok || string(rawCached) != string(raw1) || fullCached["fingerprint"] != fp1 {
		t.Fatalf("cached full snapshot mismatch")
	}

	manager.mu.Lock()
	manager.lastSaved = time.Now()
	manager.mu.Unlock()
	manager.progress(id, 4096, 8192, 0.5)

	afterProgress, err := manager.snapshotSince(fp1)
	if err != nil {
		t.Fatal(err)
	}
	fp2, _ := afterProgress["fingerprint"].(string)
	if fp2 == "" || fp2 == fp1 {
		t.Fatalf("progress update should invalidate cached fingerprint: fp1=%s fp2=%s", fp1, fp2)
	}
	raw2, ok := afterProgress["jobs"].(json.RawMessage)
	if !ok {
		t.Fatalf("expected jobs after progress update")
	}
	var jobs2 []nativeDownloadJob
	if err := json.Unmarshal(raw2, &jobs2); err != nil || len(jobs2) != 1 || jobs2[0].Bytes != 4096 || jobs2[0].Progress != 0.5 {
		t.Fatalf("unexpected jobs after progress: err=%v jobs=%+v", err, jobs2)
	}

	if err := manager.control(id, "pause"); err != nil {
		t.Fatal(err)
	}
	afterPause, err := manager.snapshotSince(fp2)
	if err != nil {
		t.Fatal(err)
	}
	fp3, _ := afterPause["fingerprint"].(string)
	if fp3 == "" || fp3 == fp2 {
		t.Fatalf("control pause should invalidate cached fingerprint")
	}
	var jobs3 []nativeDownloadJob
	if err := json.Unmarshal(afterPause["jobs"].(json.RawMessage), &jobs3); err != nil || len(jobs3) != 1 || jobs3[0].State != "paused" {
		t.Fatalf("unexpected jobs after pause: err=%v jobs=%+v", err, jobs3)
	}

	Unregister(source)
	afterUnregister, err := manager.snapshotSince(fp3)
	if err != nil {
		t.Fatal(err)
	}
	fp4, _ := afterUnregister["fingerprint"].(string)
	if fp4 == "" || fp4 == fp3 {
		t.Fatalf("provider unregister should invalidate cached snapshot")
	}
	if string(afterUnregister["jobs"].(json.RawMessage)) != "[]" {
		t.Fatalf("expected empty jobs after unregister, got %s", string(afterUnregister["jobs"].(json.RawMessage)))
	}

	descriptor := SourceDescriptor{ID: source, Name: "测试源"}
	Register(descriptor, func(Host) Provider {
		return &registryTestProvider{descriptor: descriptor}
	})
	afterRegister, err := manager.snapshotSince(fp4)
	if err != nil {
		t.Fatal(err)
	}
	if afterRegister["fingerprint"] != fp3 {
		t.Fatalf("expected fingerprint %s after re-register, got %v", fp3, afterRegister["fingerprint"])
	}
}

func BenchmarkDownloadSnapshotSinceHit(b *testing.B) {
	source := "dl-snapshot-bench"
	descriptor := SourceDescriptor{ID: source, Name: "测试源"}
	Register(descriptor, func(Host) Provider {
		return &registryTestProvider{descriptor: descriptor}
	})
	b.Cleanup(func() { Unregister(source) })

	manager := &nativeDownloads{
		root:       b.TempDir(),
		jobs:       map[string]*nativeDownloadRecord{},
		active:     map[string]context.CancelFunc{},
		converting: map[string]bool{},
	}
	drama := testDownloadDrama(source, "bench")
	for ep := 1; ep <= 100; ep++ {
		id := nativeDownloadID(drama.ID, ep)
		manager.jobs[id] = &nativeDownloadRecord{
			nativeDownloadJob: nativeDownloadJob{
				ID:       id,
				Drama:    drama,
				Chapter:  testDownloadChapter(source, "ep", ep),
				Index:    ep,
				Quality:  1080,
				State:    "completed",
				Bytes:    1024,
				Total:    1024,
				Progress: 1,
				Created:  int64(ep),
			},
		}
	}
	res, err := manager.snapshotSince("")
	if err != nil {
		b.Fatal(err)
	}
	fp := res["fingerprint"].(string)
	b.ReportAllocs()
	b.ResetTimer()
	for b.Loop() {
		if _, err := manager.snapshotSince(fp); err != nil {
			b.Fatal(err)
		}
	}
}
