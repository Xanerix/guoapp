package core

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func buildSegments(prefix string, count int, seconds float64) string {
	var builder strings.Builder
	for i := 0; i < count; i++ {
		fmt.Fprintf(&builder, "#EXTINF:%.3f,\n%s_%03d.ts\n", seconds, prefix, i)
	}
	return builder.String()
}

func TestFilterHLSAdsRemovesMidrollDiscontinuityBlock(t *testing.T) {
	raw := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		buildSegments("main_a", 10, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("ad", 3, 4) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("main_b", 10, 6) +
		"#EXT-X-ENDLIST\n"

	filtered := FilterHLSAds(raw, "https://cdn.example/video/index.m3u8")
	if strings.Contains(filtered, "ad_000.ts") || strings.Contains(filtered, "#EXT-X-DISCONTINUITY") {
		t.Fatalf("midroll ad was not stripped:\n%s", filtered)
	}
	if !strings.Contains(filtered, "main_a_009.ts") || !strings.Contains(filtered, "main_b_000.ts") {
		t.Fatalf("main segments were unexpectedly dropped:\n%s", filtered)
	}
	if got := M3u8Duration(filtered); got.Seconds() != 120 {
		t.Fatalf("expected 120s duration after filtering, got %v", got)
	}
}

func TestFilterHLSAdsRemovesForeignPrerollAd(t *testing.T) {
	raw := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		"#EXTINF:5.000,\nhttps://ads.example/promo/01.ts\n" +
		"#EXTINF:5.000,\nhttps://ads.example/promo/02.ts\n" +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("main", 20, 6) +
		"#EXT-X-ENDLIST\n"

	filtered := FilterHLSAds(raw, "https://cdn.example/video/index.m3u8")
	if strings.Contains(filtered, "ads.example") || strings.Contains(filtered, "#EXT-X-DISCONTINUITY") {
		t.Fatalf("foreign preroll ad was not stripped:\n%s", filtered)
	}
	if !strings.Contains(filtered, "main_000.ts") || !strings.Contains(filtered, "main_019.ts") {
		t.Fatalf("main segments missing:\n%s", filtered)
	}
}

func TestFilterHLSAdsPreservesEncryptionAcrossRemovedAd(t *testing.T) {
	raw := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		"#EXT-X-KEY:METHOD=AES-128,URI=\"main.key\"\n" +
		buildSegments("main_a", 10, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		"#EXT-X-KEY:METHOD=NONE\n" +
		buildSegments("ad", 2, 5) +
		"#EXT-X-DISCONTINUITY\n" +
		"#EXT-X-KEY:METHOD=AES-128,URI=\"main.key\"\n" +
		buildSegments("main_b", 10, 6) +
		"#EXT-X-ENDLIST\n"

	filtered := FilterHLSAds(raw, "https://cdn.example/video/index.m3u8")
	if strings.Contains(filtered, "ad_000.ts") || strings.Contains(filtered, "METHOD=NONE") {
		t.Fatalf("ad or ad key leaked:\n%s", filtered)
	}
	if !strings.Contains(filtered, "#EXT-X-KEY:METHOD=AES-128,URI=\"main.key\"") {
		t.Fatalf("main encryption key missing:\n%s", filtered)
	}
}

func TestFilterHLSAdsRestoresInheritedKeyWhenAdCarriesKeyTag(t *testing.T) {
	raw := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		"#EXT-X-KEY:METHOD=AES-128,URI=\"k1.key\"\n" +
		buildSegments("main_a", 10, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		"#EXT-X-KEY:METHOD=AES-128,URI=\"k2.key\"\n" +
		buildSegments("ad", 2, 5) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("main_b", 10, 6) +
		"#EXT-X-ENDLIST\n"

	filtered := FilterHLSAds(raw, "https://cdn.example/video/index.m3u8")
	if strings.Contains(filtered, "ad_000.ts") {
		t.Fatalf("ad was not stripped:\n%s", filtered)
	}
	k2Pos := strings.Index(filtered, "k2.key")
	mainBPos := strings.Index(filtered, "main_b_000.ts")
	if k2Pos < 0 || k2Pos > mainBPos {
		t.Fatalf("inherited key for main_b was lost:\n%s", filtered)
	}
}

func TestFilterHLSAdsKeepsNormalEqualLengthBlocksAndLiveStreams(t *testing.T) {
	equalBlocks := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		buildSegments("p1", 3, 5) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("p2", 3, 5) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("p3", 3, 5) +
		"#EXT-X-ENDLIST\n"
	if got := FilterHLSAds(equalBlocks, "https://cdn.example/video/index.m3u8"); got != equalBlocks {
		t.Fatalf("equal-length legitimate blocks should not be modified:\n%s", got)
	}

	live := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		buildSegments("main_a", 10, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("ad", 2, 4) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("main_b", 10, 6)
	if got := FilterHLSAds(live, "https://cdn.example/live/index.m3u8"); got != live {
		t.Fatalf("live playlist without ENDLIST should not be modified")
	}

	sameOriginOutro := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		buildSegments("main", 20, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("outro", 2, 5) +
		"#EXT-X-ENDLIST\n"
	if got := FilterHLSAds(sameOriginOutro, "https://cdn.example/video/index.m3u8"); got != sameOriginOutro {
		t.Fatalf("same-origin outro block should not be removed:\n%s", got)
	}
}

func TestStreamAndDownloadRespectFilterHLSAdsSetting(t *testing.T) {
	raw := "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n" +
		buildSegments("main_a", 10, 6) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("ad", 2, 5) +
		"#EXT-X-DISCONTINUITY\n" +
		buildSegments("main_b", 10, 6) +
		"#EXT-X-ENDLIST\n"

	dir := t.TempDir()
	legacy := `{"proxyMode":"auto","proxyUrl":"","catalogConcurrency":3,"downloadConcurrency":2,"downloadBySource":false}`
	if err := os.WriteFile(filepath.Join(dir, "resource-settings.json"), []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	engine, err := newNativeEngine(dir, filepath.Join(dir, "cache"), filepath.Join(dir, "downloads"))
	if err != nil {
		t.Fatal(err)
	}
	if !engine.resourceSettings().FilterHLSAds {
		t.Fatal("legacy resource-settings.json without filterHlsAds should default to true")
	}

	media := ProviderMedia{URL: "https://cdn.example/video/index.m3u8", Playlist: raw}
	bundleFiltered, err := engine.downloads.downloadBundle(context.Background(), media, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(bundleFiltered.assets) != 20 {
		t.Fatalf("expected 20 main assets when filtering is enabled, got %d", len(bundleFiltered.assets))
	}

	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })
	entryURL, token := stream.nativeOpen("test", media)
	t.Cleanup(func() { stream.nativeRelease(token) })
	client := &http.Client{Timeout: 2 * time.Second}
	fetchPlaylist := func() string {
		t.Helper()
		resp, err := client.Get(entryURL)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(resp.Body)
		if err != nil {
			t.Fatal(err)
		}
		return string(body)
	}

	if got := fetchPlaylist(); strings.Contains(got, "#EXT-X-DISCONTINUITY") || strings.Count(got, "#EXTINF:") != 20 {
		t.Fatalf("stream proxy should strip ad segments when enabled:\n%s", got)
	}

	updated := engine.resourceSettings()
	updated.FilterHLSAds = false
	if _, err := engine.saveResourceSettings(updated); err != nil {
		t.Fatal(err)
	}
	if got := fetchPlaylist(); !strings.Contains(got, "#EXT-X-DISCONTINUITY") || strings.Count(got, "#EXTINF:") != 22 {
		t.Fatalf("stream proxy should keep all segments when filtering is disabled:\n%s", got)
	}

	bundleUnfiltered, err := engine.downloads.downloadBundle(context.Background(), media, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(bundleUnfiltered.assets) != 22 {
		t.Fatalf("expected 22 assets when filtering is disabled, got %d", len(bundleUnfiltered.assets))
	}
}
