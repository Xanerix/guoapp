package core

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPlaybackCacheResourceSettings(t *testing.T) {
	dir := t.TempDir()
	legacy := `{"proxyMode":"direct","downloadConcurrency":4,"filterHlsAds":false,"sourceProxies":{"group":{"mode":"direct"}}}`
	if err := os.WriteFile(filepath.Join(dir, "resource-settings.json"), []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	router := &proxyRouter{}
	engine := &nativeEngine{directory: dir, downloader: &Downloader{proxyRouter: router, limiter: newRequestLimiter(3, 0)}}
	engine.loadResourceSettings()
	settings := engine.settings
	if settings.PlaybackCacheMiB != 512 || settings.DownloadConcurrency != 4 || settings.FilterHLSAds {
		t.Fatalf("legacy settings = %+v", settings)
	}

	router.systemRead = time.Now()
	settings.SourceProxies = map[string]nativeSourceProxy{"group": {Mode: "direct"}}
	settings.PlaybackCacheMiB = 0
	if _, err := engine.saveResourceSettings(settings); err != nil {
		t.Fatal(err)
	}
	if router.systemRead.IsZero() {
		t.Fatal("cache limit change reset the network")
	}
	settings.PlaybackCacheMiB = -1
	if _, err := engine.saveResourceSettings(settings); err == nil || engine.settings.PlaybackCacheMiB != 0 {
		t.Fatal("invalid limit was accepted or changed the active limit")
	}
	engine.loadResourceSettings()
	if engine.settings.PlaybackCacheMiB != 0 || engine.settings.DownloadConcurrency != 4 || engine.settings.FilterHLSAds {
		t.Fatalf("reloaded settings = %+v", engine.settings)
	}

	settings = engine.settings
	settings.ProxyMode = "auto"
	if _, err := engine.saveResourceSettings(settings); err != nil {
		t.Fatal(err)
	}
	if !router.systemRead.IsZero() {
		t.Fatal("proxy change did not reset the network")
	}
}
