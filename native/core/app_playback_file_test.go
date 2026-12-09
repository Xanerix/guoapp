package core

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestLocalFilePlaybackUsesEpisodeDanmaku(t *testing.T) {
	provider := &danmakuTestProvider{
		batches: func(startMS, durationMS int64) DanmakuPage {
			return DanmakuPage{
				EpisodeID: "video-ep3",
				StartMS:   startMS,
				NextMS:    durationMS,
				Items: []DanmakuItem{
					{ID: "a", Text: "第一条", TimeMS: 1200},
					{ID: "b", Text: "第二条", TimeMS: 2400},
				},
			}
		},
	}
	engine, _ := newDanmakuTestEngine(t, "localfiletest", provider)
	file := filepath.Join(t.TempDir(), "外站下载的第3集.mp4")
	if err := os.WriteFile(file, []byte("mp4data"), 0600); err != nil {
		t.Fatal(err)
	}
	input := nativeInput{
		Action:  "localFilePlayback",
		File:    file,
		Drama:   LibraryDrama{ID: "localfiletest:200", Source: "localfiletest", Title: "测试剧"},
		Chapter: Chapter{ID: "ep3", Source: "localfiletest", Title: "第3集"},
		Index:   3,
	}
	plan, err := engine.nativeLocalFilePlayback(context.Background(), input)
	if err != nil {
		t.Fatalf("nativeLocalFilePlayback failed: %v", err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	if !plan.Local || plan.URL != file || plan.Session == "" || plan.DanmakuID != "video-ep3" || plan.DanmakuLocal {
		t.Fatalf("unexpected plan: %+v", plan)
	}
	page, err := engine.nativeDanmaku(context.Background(), nativeInput{
		PlaybackSession: plan.Session,
		StartMS:         0,
		DurationMS:      60000,
	})
	if err != nil {
		t.Fatalf("nativeDanmaku failed: %v", err)
	}
	if page.EpisodeID != "video-ep3" || len(page.Items) != 2 || provider.calls == 0 {
		t.Fatalf("unexpected danmaku page: %+v calls=%d", page, provider.calls)
	}
}

func TestLocalFilePlaybackRejectsMissingFile(t *testing.T) {
	provider := &danmakuTestProvider{}
	engine, _ := newDanmakuTestEngine(t, "localfilemiss", provider)
	input := nativeInput{
		Action:  "localFilePlayback",
		File:    filepath.Join(t.TempDir(), "不存在.mp4"),
		Drama:   LibraryDrama{ID: "localfilemiss:201", Source: "localfilemiss", Title: "测试剧"},
		Chapter: Chapter{ID: "ep2", Source: "localfilemiss"},
		Index:   2,
	}
	if _, err := engine.nativeLocalFilePlayback(context.Background(), input); err == nil {
		t.Fatal("expected an error for a missing local file")
	}
}
