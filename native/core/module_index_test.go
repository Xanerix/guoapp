package core

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"testing/fstest"
	"time"
)

const (
	testIndexA = "https://a.example.org/index.json"
	testIndexB = "https://b.example.org/index.json"
)

func testIndexEntry(id, manifest, code string) moduleIndexEntry {
	return moduleIndexEntry{ID: id, Name: id, Version: "1.0.0", API: 2, Repo: "owner/repo", Tag: "v1.0.0", SHA256: map[string]string{
		moduleManifest: fmt.Sprintf("%x", sha256.Sum256([]byte(manifest))),
		moduleEntry:    fmt.Sprintf("%x", sha256.Sum256([]byte(code))),
	}}
}

func testIndexJSON(t *testing.T, entries ...moduleIndexEntry) string {
	t.Helper()
	data, err := json.Marshal(map[string]any{"format": 1, "modules": entries})
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func newIndexTestEngine(t *testing.T, transport http.RoundTripper) *nativeEngine {
	t.Helper()
	dir := t.TempDir()
	return &nativeEngine{directory: dir, cacheDirectory: t.TempDir(), downloader: &Downloader{cfg: Config{dataDir: dir}}, moduleTransport: transport}
}

func testStore(t *testing.T, engine *nativeEngine, address string) []moduleIndexEntry {
	t.Helper()
	store, err := engine.moduleStore(context.Background(), address)
	if err != nil {
		t.Fatal(err)
	}
	return store["items"].([]moduleIndexEntry)
}

func prepareIndexEntry(engine *nativeEngine, entry moduleIndexEntry) (nativeModuleInfo, error) {
	return engine.prepareModule(context.Background(), "", "", entry.ID, entry.Bundled, entry.IndexURL, entry.Revision)
}

func TestModuleIndexInstallFallsBackAndVerifies(t *testing.T) {
	const manifest = `{"id":"alpha","name":"alpha","version":"1.0.0","runtime":"js","api":2,"adult":false}`
	const code = `module.exports = {};`
	entry := testIndexEntry("alpha", manifest, code)
	entry.IndexURL, entry.Revision = testIndexB, "fake"
	sub := entry
	sub.Path = "alpha_01-v2"
	renamed := entry
	renamed.ID = "renamed"
	badCode := testIndexEntry("badcode", manifest, "wrong")
	badManifest := testIndexEntry("badmanifest", "wrong", code)
	index := testIndexJSON(t, entry, renamed, badCode, badManifest)
	indexHits, staleHits := 0, 0
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if !requiresPublicNetworkOnly(req.Context()) || req.URL.Scheme != "https" {
			t.Fatal("unguarded request")
		}
		switch req.URL.String() {
		case testIndexA:
			indexHits++
			return testHTTPResponse(req, 200, nil, index), nil
		case testIndexB:
			indexHits++
			return testHTTPResponse(req, 200, nil, testIndexJSON(t, sub)), nil
		}
		if req.URL.Host == "raw.githubusercontent.com" {
			staleHits++
			return testHTTPResponse(req, 200, nil, "stale"), nil
		}
		switch req.URL.Path {
		case "/gh/owner/repo@v1.0.0/manifest.json", "/gh/owner/repo@v1.0.0/alpha_01-v2/manifest.json":
			return testHTTPResponse(req, 200, nil, manifest), nil
		case "/gh/owner/repo@v1.0.0/main.js", "/gh/owner/repo@v1.0.0/alpha_01-v2/main.js":
			return testHTTPResponse(req, 200, nil, code), nil
		}
		return testHTTPResponse(req, 404, nil, ""), nil
	}))
	_ = testStore(t, engine, "")
	if indexHits != 0 {
		t.Fatal("bundled query requested a remote index")
	}
	a, b := testStore(t, engine, testIndexA), testStore(t, engine, testIndexB)
	if len(a) != 4 || len(b) != 1 || b[0].Path != sub.Path || a[0].IndexURL != testIndexA || a[0].Revision == "" || a[0].Revision == "fake" || a[0].Revision == b[0].Revision {
		t.Fatalf("indexes: %+v %+v", a, b)
	}
	for _, selected := range []moduleIndexEntry{a[0], b[0], a[0]} {
		info, err := prepareIndexEntry(engine, selected)
		if err != nil || info.ID != "alpha" || info.IndexURL != selected.IndexURL || info.Bundled || info.Token == "" {
			t.Fatalf("preview: %+v %v", info, err)
		}
	}
	if indexHits != 2 || staleHits != 6 {
		t.Fatalf("index hits %d, stale hits %d", indexHits, staleHits)
	}
	for i, want := range []string{"实际是模块 alpha", "校验不符", "校验不符"} {
		if _, err := prepareIndexEntry(engine, a[i+1]); err == nil || !strings.Contains(err.Error(), want) {
			t.Fatalf("%s: %v", a[i+1].ID, err)
		}
	}
	for _, revision := range []string{"", b[0].Revision, "fake"} {
		if _, err := engine.prepareModule(context.Background(), "", "", "alpha", false, testIndexA, revision); !errors.Is(err, errModuleIndexExpired) {
			t.Fatal(err)
		}
	}
	info, err := prepareIndexEntry(engine, a[0])
	if err != nil {
		t.Fatal(err)
	}
	entry.Version = "1.0.1"
	index = testIndexJSON(t, entry)
	changed := testStore(t, engine, testIndexA)[0]
	if _, err := prepareIndexEntry(engine, a[0]); !errors.Is(err, errModuleIndexExpired) {
		t.Fatalf("stale revision: %v", err)
	}
	if _, err := engine.installModule(info.Token, true); !errors.Is(err, errModuleIndexExpired) {
		t.Fatalf("stale preview: %v", err)
	}
	if _, err := prepareIndexEntry(engine, changed); err == nil || !strings.Contains(err.Error(), "不一致") {
		t.Fatalf("manifest mismatch: %v", err)
	}
	if _, err := prepareIndexEntry(engine, b[0]); err != nil {
		t.Fatal(err)
	}
	snapshot := engine.moduleIndexes.byURL[testIndexB]
	snapshot.fetched = time.Now().Add(-moduleIndexTTL)
	engine.moduleIndexes.byURL[testIndexB] = snapshot
	if _, err := prepareIndexEntry(engine, b[0]); !errors.Is(err, errModuleIndexExpired) {
		t.Fatalf("expired: %v", err)
	}
}

func TestModuleIndexRawMirrorKeepsOrigin(t *testing.T) {
	const raw = "https://raw.githubusercontent.com/owner/repo/refs/heads/main/catalog/index.json"
	const mirror = "https://cdn.jsdelivr.net/gh/owner/repo@main/catalog/index.json"
	entry := testIndexEntry("alpha", "x", "y")
	var calls []string
	offline := true
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		address := req.URL.String()
		calls = append(calls, address)
		if !requiresPublicNetworkOnly(req.Context()) || (address != raw && address != mirror) {
			t.Fatalf("unexpected request: %s", address)
		}
		if address == raw && offline {
			return nil, errors.New("offline")
		}
		return testHTTPResponse(req, 200, nil, testIndexJSON(t, entry)), nil
	}))
	first := testStore(t, engine, raw)[0]
	offline = false
	second := testStore(t, engine, raw)[0]
	if strings.Join(calls, " ") != raw+" "+mirror+" "+raw || first.IndexURL != raw || first.Revision != second.Revision {
		t.Fatalf("calls %v, origin %q, revisions %s / %s", calls, first.IndexURL, first.Revision, second.Revision)
	}
}

func TestModuleIndexFallsBackThroughAllProxies(t *testing.T) {
	const raw = "https://raw.githubusercontent.com/owner/repo/refs/heads/main/catalog/index.json"
	want := []string{
		raw,
		"https://cdn.jsdelivr.net/gh/owner/repo@main/catalog/index.json",
		"https://fastly.jsdelivr.net/gh/owner/repo@main/catalog/index.json",
		"https://testingcf.jsdelivr.net/gh/owner/repo@main/catalog/index.json",
		"https://gh-proxy.org/" + raw,
		"https://gh-proxy.com/" + raw,
		"https://edgeone.gh-proxy.org/" + raw,
		"https://ghfast.top/" + raw,
	}
	calls := 0
	var budget time.Duration
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if calls >= len(want) || req.URL.String() != want[calls] || !requiresPublicNetworkOnly(req.Context()) {
			t.Fatalf("unexpected request %d: %s", calls, req.URL)
		}
		deadline, ok := req.Context().Deadline()
		if !ok {
			t.Fatal("missing timeout")
		}
		budget += time.Until(deadline)
		calls++
		if calls < len(want) {
			return testHTTPResponse(req, http.StatusBadGateway, nil, ""), nil
		}
		return testHTTPResponse(req, 200, nil, testIndexJSON(t, testIndexEntry("alpha", "x", "y"))), nil
	}))
	entries := testStore(t, engine, raw)
	if calls != len(want) || budget >= time.Minute || len(entries) != 1 || entries[0].IndexURL != raw {
		t.Fatalf("calls=%d budget=%s entries=%v", calls, budget, entries)
	}
}

func TestModuleIndexDoesNotReplaceDeletedOrInvalidIndex(t *testing.T) {
	const address = "https://raw.githubusercontent.com/owner/repo/main/index.json"
	for _, status := range []int{http.StatusNotFound, http.StatusUnauthorized, http.StatusOK} {
		engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() != address {
				t.Fatal("unexpected mirror", req.URL)
			}
			return testHTTPResponse(req, status, nil, `{"format":2,"modules":[]}`), nil
		}))
		if _, err := engine.moduleStore(context.Background(), address); err == nil {
			t.Fatal("unexpected success", status)
		}
	}
}

func TestModuleIndexMirrorsOnlyPublicRawPaths(t *testing.T) {
	const root = "https://raw.githubusercontent.com/owner/repo/"
	for _, address := range []string{testIndexA, root + "main/index.json?token=private", root + "main/../index.json", root + "main/a%2fb", root + "main", "https://raw.githubusercontent.com.evil.org/a/b/main/index.json", "https://raw.githubusercontent.com:8080/a/b/main/index.json"} {
		if mirrors := moduleIndexMirrors(address); len(mirrors) != 0 {
			t.Errorf("unexpected mirrors for %s: %v", address, mirrors)
		}
	}
	for _, ref := range []string{"main", "refs/heads/main", "refs/tags/v1.0.0"} {
		mirrors := moduleIndexMirrors(root + ref + "/index.json")
		if len(mirrors) == 0 || strings.Contains(mirrors[0], "refs/") || !strings.HasSuffix(mirrors[0], "/index.json") {
			t.Errorf("bad mirrors for %s: %v", ref, mirrors)
		}
	}
}

func TestModuleIndexSkipsUnsupportedBeforeSelection(t *testing.T) {
	legacy := testIndexEntry("legacy", "x", "y")
	legacy.API = 1
	video := testIndexEntry("video", "x", "y")
	video.Kind = "video"
	rows := []moduleIndexEntry{legacy, video}
	for _, kind := range []string{"comic", "novel", "mixed", "future"} {
		bad := video
		bad.ID, bad.Kind = kind, kind
		rows = append(rows, bad)
	}
	newer := video
	newer.ID, newer.Capabilities = legacy.ID, []string{"search", "library"}
	rows = append(rows, newer)
	got, err := parseModuleIndex([]byte(testIndexJSON(t, rows...)))
	if err != nil || len(got) != 2 || got[0].API != 1 || got[1].ID != video.ID {
		t.Fatalf("unexpected selection: %+v %v", got, err)
	}
}

func TestModuleIndexUnsupportedManifestSkipsScript(t *testing.T) {
	const manifest = `{"id":"example","name":"Example","runtime":"js","api":2,"version":"1.0.0","adult":false,"capabilities":["library"]}`
	entry := testIndexEntry("example", manifest, "unused")
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.URL.String() == testIndexA {
			return testHTTPResponse(req, 200, nil, testIndexJSON(t, entry)), nil
		}
		if !strings.HasSuffix(req.URL.Path, "/manifest.json") {
			t.Fatalf("unexpected script request: %v", req.URL)
		}
		return testHTTPResponse(req, 200, nil, manifest), nil
	}))
	selected := testStore(t, engine, testIndexA)[0]
	if _, err := prepareIndexEntry(engine, selected); !errors.Is(err, errUnknownModuleCapability) || len(engine.modulePreviews) != 0 {
		t.Fatalf("unexpected preview result: %v", err)
	}
	if len(testStore(t, engine, testIndexA)) != 0 {
		t.Fatal("refresh offered the same unsupported manifest")
	}
	entry.SHA256[moduleManifest] = strings.Repeat("a", 64)
	if len(testStore(t, engine, testIndexA)) != 1 {
		t.Fatal("a changed manifest must be checked again")
	}
}

func TestModuleIndexFiltering(t *testing.T) {
	previous := bundledModules
	bundledModules = fstest.MapFS{"builtin/manifest.json": {Data: []byte(`{}`)}}
	t.Cleanup(func() { bundledModules = previous })
	entry := testIndexEntry("alpha", "x", "y")
	rows := []moduleIndexEntry{entry}
	for _, path := range []string{".", "..", "a/..", "/abs", "a/b", `a\b`, "%2e%2e", "a?b", "a#b", "a:b"} {
		bad := entry
		bad.ID, bad.Path = "bad", path
		rows = append(rows, bad)
	}
	for _, repo := range []string{"../repo", "owner/..", "owner/.", "owner/repo/a", "a:b/repo"} {
		bad := entry
		bad.ID, bad.Repo = "bad", repo
		rows = append(rows, bad)
	}
	for _, id := range []string{"builtin", "hongguo", "lie"} {
		bad := entry
		bad.ID, bad.Bundled = id, id == "lie"
		rows = append(rows, bad)
	}
	for _, api := range []int{1, 2, 3} {
		next := entry
		next.Version, next.API = "1.2.0", api
		if api == 1 {
			next.Version = "9.0.0"
		}
		rows = append(rows, next)
	}
	entries, err := parseModuleIndex([]byte(testIndexJSON(t, rows...)))
	if err != nil || len(entries) != 1 || entries[0].ID != "alpha" || entries[0].Version != "1.2.0" || entries[0].API != 2 {
		t.Fatalf("entries: %+v %v", entries, err)
	}
	for _, raw := range []string{
		`{"modules":[]}`,
		`{"format":0,"modules":[]}`,
		`{"format":-1,"modules":[]}`,
		`{"format":1}`,
		`{"format":1,"modules":null}`,
		`bad`,
	} {
		if _, err := parseModuleIndex([]byte(raw)); err == nil || err.Error() != "模块仓库索引格式无效，请检查订阅地址" {
			t.Fatalf("invalid index %s: %v", raw, err)
		}
	}
	if _, err := parseModuleIndex([]byte(`{"format":2,"modules":[]}`)); err == nil || err.Error() != "索引格式为第 2 版，请更新应用" {
		t.Fatalf("future index: %v", err)
	}
}

func TestModuleResourceHTTPSAndRedirects(t *testing.T) {
	var redirect string
	hits := 0
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		hits++
		if req.URL.String() == testIndexA {
			return testHTTPResponse(req, 302, map[string]string{"Location": redirect}, ""), nil
		}
		if req.Header.Get("Referer") != "" || req.Header.Get("Authorization") != "" || !requiresPublicNetworkOnly(req.Context()) {
			t.Fatal("unsafe redirect request")
		}
		return testHTTPResponse(req, 200, nil, `{"format":1,"modules":[]}`), nil
	}))
	ctx := context.Background()
	for _, bad := range []string{"http://example.org/", "https://@example.org/", "https://user:pw@example.org/", testIndexB + "#", testIndexB + "#abc", "https://localhost/", "https://127.0.0.1/", "https://[::ffff:192.168.0.1]/", "https://169.254.169.254/", "https://example.org/a/../x", "https://example.org/%2e%2e/x", "https://example.org/%252e%252e%252fx", "https://example.org/a%5cb", "../index.json"} {
		hits = 0
		if _, err := engine.moduleStore(ctx, bad); err == nil || hits != 0 {
			t.Fatalf("unsafe index %q: %v, hits %d", bad, err, hits)
		}
		redirect = bad
		if _, err := engine.moduleStore(ctx, testIndexA); err == nil || hits != 1 {
			t.Fatalf("unsafe redirect %q: %v, hits %d", bad, err, hits)
		}
	}
	redirect = testIndexB
	if items := testStore(t, engine, testIndexA); len(items) != 0 {
		t.Fatalf("unexpected result: %+v", items)
	}
	for _, address := range moduleFileAddresses("owner/repo", "v1.0.0", "test/main.js") {
		if !validModuleResourceURL(address) {
			t.Fatalf("rejected mirror %s", address)
		}
	}
}
