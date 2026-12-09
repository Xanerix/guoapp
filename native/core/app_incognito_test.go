package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type incognitoTestProvider struct {
	Provider
	descriptor SourceDescriptor
}

func (p *incognitoTestProvider) Descriptor() SourceDescriptor { return p.descriptor }

func TestNativeIncognitoPreventsDiskWritesAndClearsMemory(t *testing.T) {
	directory, cache := t.TempDir(), t.TempDir()
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x2a}, 64)...)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(png)
	}))
	defer server.Close()

	adultProvider := &incognitoTestProvider{descriptor: SourceDescriptor{ID: "adult1", Name: "Adult", Adult: true, BaseURL: server.URL}}
	normalProvider := &incognitoTestProvider{descriptor: SourceDescriptor{ID: "normal1", Name: "Normal", Adult: false, BaseURL: server.URL}}

	downloader := &Downloader{
		cfg:         Config{dataDir: directory, cacheDir: cache},
		client:      server.Client(),
		providers:   map[string]Provider{"adult1": adultProvider, "normal1": normalProvider},
		diagnostics: newDiagnosticLog(directory),
	}
	engine := &nativeEngine{
		downloader:     downloader,
		directory:      directory,
		cacheDirectory: cache,
		catalogs:       map[string][]LibraryDrama{},
		catalogStates:  map[string]nativeCatalogState{},
		covers:         newNativeCoverCache(cache, downloader),
	}

	engine.syncIncognito("adult", false)

	adultDrama := LibraryDrama{ID: "adult1:a1", Source: "adult1", Title: "Secret", Cover: server.URL + "/a.png"}
	normalDrama := LibraryDrama{ID: "normal1:n1", Source: "normal1", Title: "Public", Cover: server.URL + "/n.png"}

	adultCatalog := nativeCatalogResult{Items: []LibraryDrama{adultDrama}, Page: 1}
	if err := engine.saveCatalogCache("adult1", &adultCatalog); err != nil {
		t.Fatalf("save adult catalog: %v", err)
	}
	engine.rememberCategories("adult1", "1", []Category{{Name: "全部"}, {ID: "c1", Name: "C1"}})
	if _, err := os.Stat(filepath.Join(cache, "catalogs.json")); !os.IsNotExist(err) {
		t.Fatalf("adult catalog wrote catalogs.json: %v", err)
	}

	normalCatalog := nativeCatalogResult{Items: []LibraryDrama{normalDrama}, Page: 1}
	if err := engine.saveCatalogCache("normal1", &normalCatalog); err != nil {
		t.Fatalf("save normal catalog: %v", err)
	}
	body, err := os.ReadFile(filepath.Join(cache, "catalogs.json"))
	if err != nil {
		t.Fatalf("read catalogs.json: %v", err)
	}
	if !strings.Contains(string(body), "normal1:n1") {
		t.Fatalf("catalogs.json missing normal drama: %s", body)
	}
	if strings.Contains(string(body), "adult1") || strings.Contains(string(body), "Secret") {
		t.Fatalf("catalogs.json leaked adult source: %s", body)
	}

	adultCover, err := engine.loadCover(context.Background(), adultDrama, false)
	if err != nil {
		t.Fatalf("load adult cover: %v", err)
	}
	if adultCover["path"] != nil {
		t.Fatalf("adult cover returned disk path: %v", adultCover["path"])
	}
	encoded, _ := adultCover["bytes"].(string)
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || !bytes.Equal(decoded, png) {
		t.Fatalf("adult cover bytes mismatch: err=%v len=%d", err, len(decoded))
	}
	if entries, err := os.ReadDir(filepath.Join(cache, "covers-v1")); err == nil && len(entries) > 0 {
		t.Fatalf("adult cover wrote files to covers-v1: %d", len(entries))
	}

	normalCover, err := engine.loadCover(context.Background(), normalDrama, false)
	if err != nil {
		t.Fatalf("load normal cover: %v", err)
	}
	if path, _ := normalCover["path"].(string); path == "" {
		t.Fatalf("normal cover missing disk path: %v", normalCover)
	}

	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "adult1", Message: "secret"})
	downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", DramaID: "adult1:a1", Message: "secret"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); !os.IsNotExist(err) {
		t.Fatalf("adult diagnostics wrote app.log: %v", err)
	}

	engine.syncIncognito("all", false)
	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "normal1", Message: "all-incognito"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); !os.IsNotExist(err) {
		t.Fatalf("all-incognito diagnostics wrote app.log: %v", err)
	}
	normalCoverAll, err := engine.loadCover(context.Background(), normalDrama, true)
	if err != nil {
		t.Fatalf("load cover in all incognito: %v", err)
	}
	if normalCoverAll["path"] != nil || normalCoverAll["bytes"] == nil {
		t.Fatalf("expected memory cover in all incognito: %v", normalCoverAll)
	}

	_ = engine.dramaSearchText(LibraryDrama{ID: adultDrama.ID, Title: adultDrama.Title, Tags: []string{"都市"}})
	if !strings.Contains(engine.dramaSearchText(LibraryDrama{ID: adultDrama.ID, Title: adultDrama.Title, Tags: []string{"古装"}}), "古装") {
		t.Fatalf("expected updated tag with same count to refresh search cache")
	}

	engine.syncIncognito("off", true)
	if len(engine.catalogs["adult1"]) != 0 {
		t.Fatalf("expected adult memory catalog to be cleared")
	}
	if len(engine.searchCache) != 0 {
		t.Fatalf("expected search cache to be cleared")
	}
	if len(engine.covers.memory) != 0 {
		t.Fatalf("expected memory covers to be cleared")
	}
	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "normal1", Message: "after-off"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); err != nil {
		t.Fatalf("expected diagnostics to resume after leaving incognito: %v", err)
	}
}
