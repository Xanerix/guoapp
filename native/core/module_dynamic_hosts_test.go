package core

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (fn roundTripFunc) RoundTrip(request *http.Request) (*http.Response, error) {
	return fn(request)
}

func testHTTPResponse(request *http.Request, status int, headers map[string]string, body string) *http.Response {
	header := make(http.Header, len(headers))
	for key, value := range headers {
		header.Set(key, value)
	}
	return &http.Response{
		StatusCode: status,
		Status:     http.StatusText(status),
		Proto:      "HTTP/1.1",
		ProtoMajor: 1,
		ProtoMinor: 1,
		Header:     header,
		Body:       io.NopCloser(strings.NewReader(body)),
		Request:    request,
	}
}

func TestDynamicHostsManifestValidationAndAPIGating(t *testing.T) {
	invalidCases := []struct {
		name     string
		manifest string
		want     string
	}{
		{
			name:     "api1_rejects_dynamic_hosts",
			manifest: `{"id":"dyn1","name":"测试","runtime":"js","api":1,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script"}}`,
			want:     "接口版本 2",
		},
		{
			name:     "api3_rejected",
			manifest: `{"id":"dyn3","name":"测试","runtime":"js","api":3,"adult":false}`,
			want:     "1~2",
		},
		{
			name:     "unknown_mode",
			manifest: `{"id":"dynmode","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"auto"}}`,
			want:     "dynamicHosts.mode",
		},
		{
			name:     "max_over_limit",
			manifest: `{"id":"dynmax","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script","max":9}}`,
			want:     "dynamicHosts.max",
		},
		{
			name:     "script_forbids_sources",
			manifest: `{"id":"dynscript","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script","sources":["nav.example.com"]}}`,
			want:     "script 模式不能声明 sources",
		},
		{
			name:     "discovered_requires_sources",
			manifest: `{"id":"dyndisc","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered"}}`,
			want:     "至少一个 sources",
		},
		{
			name:     "source_must_be_in_hosts",
			manifest: `{"id":"dynsrc","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["other.example.com"],"dynamicHosts":{"mode":"discovered","sources":["nav.example.com"]}}`,
			want:     "须同时声明在 hosts 中",
		},
		{
			name:     "source_url_rejects_dot_segments",
			manifest: `{"id":"dyndot","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com/a/../b"]}}`,
			want:     "路径无效",
		},
		{
			name:     "source_url_rejects_http_when_https_only",
			manifest: `{"id":"dynhttp","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["http://nav.example.com/nav"]}}`,
			want:     "协议不允许",
		},
		{
			name:     "source_url_rejects_nonstandard_port",
			manifest: `{"id":"dynport","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com:8443/nav"]}}`,
			want:     "非标准端口",
		},
	}
	for _, tc := range invalidCases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := parseModule([]byte(tc.manifest), []byte(`module.exports = {};`)); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("parseModule error = %v, want substring %q", err, tc.want)
			}
		})
	}

	validDiscovered := `{"id":"dynok","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com","*.cdn.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com/feed/nav.json","*.cdn.example.com"]}}`
	module, err := parseModule([]byte(validDiscovered), []byte(`module.exports = {};`))
	if err != nil {
		t.Fatalf("valid discovered manifest rejected: %v", err)
	}
	if module.manifest.DynamicHosts.effectiveMax() != dynamicHostsDefaultMax || !module.manifest.DynamicHosts.httpsOnly() {
		t.Fatalf("defaults = max %d, httpsOnly %v", module.manifest.DynamicHosts.effectiveMax(), module.manifest.DynamicHosts.httpsOnly())
	}

	v1Dir := writeTestModule(t, `{"id":"v1gate","name":"旧版","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  categories() {
    return [{ id: typeof host.setDynamicHosts, name: typeof host.dynamicHosts + "|" + typeof host.discoveredHosts }];
  },
};`)
	v1Mod, err := readModule(v1Dir)
	if err != nil {
		t.Fatal(err)
	}
	categories, err := v1Mod.provider(&moduleTestHost{}).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "undefined" || categories[0].Name != "undefined|undefined" {
		t.Fatalf("v1 host exposed v2 dynamic host apis: %+v, %v", categories, err)
	}
}

func TestDynamicHostNormalizationAndSubdomainScope(t *testing.T) {
	rejected := []string{
		"",
		"localhost",
		"sub.localhost",
		"printer.local",
		"intranet.internal",
		"router.lan",
		"127.0.0.1",
		"8.8.8.8",
		"::1",
		"com",
		"co.uk",
		"pages.dev",
		"github.io",
		"*.site123.xyz",
		"https://site123.xyz",
		"site123.xyz:443",
		"bad.invalid",
		"bad.test",
		"bad.example",
		"bad.home.arpa",
	}
	for _, host := range rejected {
		if normalized, err := normalizeDynamicHost(host); err == nil {
			t.Fatalf("normalizeDynamicHost(%q) unexpectedly succeeded with %q", host, normalized)
		}
	}
	for _, host := range []string{"Site123.XYZ.", "www.site123.xyz", "foo.pages.dev", "bar.github.io"} {
		if _, err := normalizeDynamicHost(host); err != nil {
			t.Fatalf("normalizeDynamicHost(%q) failed: %v", host, err)
		}
	}

	wwwEntries := buildDynamicHostEntries([]string{"www.site123.xyz"}, true)
	for _, allowed := range []string{"site123.xyz", "www.site123.xyz", "api.site123.xyz", "v2.api.site123.xyz"} {
		if !dynamicHostMatches(wwwEntries, true, allowed) {
			t.Fatalf("www entry did not match %s", allowed)
		}
	}
	if dynamicHostMatches(wwwEntries, true, "other.xyz") {
		t.Fatal("www entry matched unrelated domain")
	}

	subEntries := buildDynamicHostEntries([]string{"app.site123.xyz"}, true)
	if !dynamicHostMatches(subEntries, true, "app.site123.xyz") || !dynamicHostMatches(subEntries, true, "v2.app.site123.xyz") {
		t.Fatal("subdomain entry did not match itself or child")
	}
	for _, forbidden := range []string{"site123.xyz", "api.site123.xyz"} {
		if dynamicHostMatches(subEntries, true, forbidden) {
			t.Fatalf("subdomain entry widened to %s", forbidden)
		}
	}

	hostedEntries := buildDynamicHostEntries([]string{"www.tenant.pages.dev"}, true)
	if !dynamicHostMatches(hostedEntries, true, "tenant.pages.dev") || !dynamicHostMatches(hostedEntries, true, "api.tenant.pages.dev") {
		t.Fatal("hosted tenant entry did not match tenant root/subdomain")
	}
	if dynamicHostMatches(hostedEntries, true, "other.pages.dev") || dynamicHostMatches(hostedEntries, true, "pages.dev") {
		t.Fatal("hosted tenant entry widened to shared suffix")
	}

	wwwPublicSuffix := buildDynamicHostEntries([]string{"www.pages.dev"}, true)
	if dynamicHostMatches(wwwPublicSuffix, true, "pages.dev") || dynamicHostMatches(wwwPublicSuffix, true, "other.pages.dev") {
		t.Fatal("www.<publicsuffix> widened to shared suffix")
	}
}

func TestDiscoveredModeEndToEndAndSourceURLPrefix(t *testing.T) {
	var seenJumpAuth, seenJumpCookie atomic.Value
	transport := roundTripFunc(func(request *http.Request) (*http.Response, error) {
		switch request.URL.String() {
		case "https://nav.demo-site.org/feed/nav.json?v=1":
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "application/json"},
				`{"url":"https:\/\/mirror-a.demo-site.xyz\/home","plain":"http://insecure-only.demo-site.xyz"}`), nil
		case "https://nav.demo-site.org/other/page.html":
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/html"},
				`<a href="https://untrusted.demo-site.xyz/">evil</a>`), nil
		case "https://nav.demo-site.org/go/noredir":
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://mirror-b.demo-site.xyz/enter"}, ""), nil
		case "https://nav.demo-site.org/go/chain":
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://jump.demo-site.xyz/step"}, ""), nil
		case "https://jump.demo-site.xyz/step":
			seenJumpAuth.Store(request.Header.Get("Authorization"))
			seenJumpCookie.Store(request.Header.Get("Cookie"))
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://final.demo-site.xyz/ok"}, ""), nil
		case "https://final.demo-site.xyz/ok":
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "landed"), nil
		case "https://mirror-a.demo-site.xyz/api/list":
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "from-a"), nil
		case "https://final.demo-site.xyz/api/list":
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "from-final"), nil
		default:
			return testHTTPResponse(request, http.StatusNotFound, nil, "not found"), nil
		}
	})

	dataDir := t.TempDir()
	downloader := &Downloader{
		cfg:           Config{dataDir: dataDir},
		client:        &http.Client{Transport: transport},
		providerHosts: map[string]string{},
		diagnostics:   newDiagnosticLog(dataDir),
	}

	directory := writeTestModule(t, `{
  "id": "disctest",
  "name": "导航测试",
  "version": "1.0.0",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "dynamicHosts": {
    "mode": "discovered",
    "sources": ["https://nav.demo-site.org/feed/nav.json", "https://nav.demo-site.org/go/"],
    "max": 3
  }
}`, `
module.exports = {
  categories() {
    host.fetch({ url: "https://nav.demo-site.org/other/page.html" });
    let rejectedUntrusted = false;
    try { host.setDynamicHosts(["untrusted.demo-site.xyz"]); } catch (e) { rejectedUntrusted = true; }

    host.fetch({ url: "https://nav.demo-site.org/feed/nav.json?v=1" });
    let rejectedHttpOnly = false;
    try { host.setDynamicHosts(["insecure-only.demo-site.xyz"]); } catch (e) { rejectedHttpOnly = true; }

    const noRedir = host.fetch({ url: "https://nav.demo-site.org/go/noredir", noRedirect: true });
    const chain = host.fetch({
      url: "https://nav.demo-site.org/go/chain",
      followRedirects: true,
      headers: { Authorization: "Bearer secret", Cookie: "sid=1" },
    });

    const active = host.setDynamicHosts(["mirror-a.demo-site.xyz", "mirror-b.demo-site.xyz", "final.demo-site.xyz"]);
    const respA = host.fetch({ url: "https://mirror-a.demo-site.xyz/api/list" });
    const respFinal = host.fetch({ url: "https://final.demo-site.xyz/api/list" });

    let rejectedPlainHttp = false;
    try { host.fetch({ url: "http://mirror-a.demo-site.xyz/api/list" }); } catch (e) { rejectedPlainHttp = true; }
    let rejectedBadPort = false;
    try { host.fetch({ url: "https://mirror-a.demo-site.xyz:8443/api/list" }); } catch (e) { rejectedBadPort = true; }

    return [{
      id: [rejectedUntrusted, rejectedHttpOnly, noRedir.status, noRedir.headers.Location[0], chain.url, rejectedPlainHttp, rejectedBadPort].join("|"),
      name: [active.join(","), respA.body, respFinal.body, host.discoveredHosts().join(",")].join("|"),
    }];
  },
};`)

	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(downloader)
	categories, err := p.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories error = %v", err)
	}
	wantID := "true|true|302|https://mirror-b.demo-site.xyz/enter|https://final.demo-site.xyz/ok|true|true"
	if len(categories) != 1 || categories[0].ID != wantID {
		t.Fatalf("id = %q, want %q", categories[0].ID, wantID)
	}
	if !strings.HasPrefix(categories[0].Name, "mirror-a.demo-site.xyz,mirror-b.demo-site.xyz,final.demo-site.xyz|from-a|from-final|") {
		t.Fatalf("name = %q", categories[0].Name)
	}
	if auth, _ := seenJumpAuth.Load().(string); auth != "" {
		t.Fatalf("cross-host redirect leaked Authorization: %q", auth)
	}
	if cookie, _ := seenJumpCookie.Load().(string); cookie != "" {
		t.Fatalf("cross-host redirect leaked Cookie: %q", cookie)
	}
}

func TestScriptModePersistenceSubsystemIntegrationAndCleanup(t *testing.T) {
	dataDir := t.TempDir()
	engine, err := newNativeEngine(dataDir, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = engine.uninstallModule("scriptdyn")
		_, _ = engine.uninstallModule("staticowner")
	})

	staticManifest := `{"id":"staticowner","name":"静态站源","version":"1.0.0","runtime":"js","api":1,"adult":false,"hosts":["owned.demo-site.xyz"]}`
	staticPkg := testModulePackage(t, "", map[string]string{moduleManifest: staticManifest, moduleEntry: `module.exports = {};`})
	staticPrepared, err := engine.prepareModule(context.Background(), staticPkg, "", "", false, "", "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(staticPrepared.Token, false); err != nil {
		t.Fatal(err)
	}

	scriptManifestV1 := `{
  "id": "scriptdyn",
  "name": "动态脚本站",
  "version": "1.0.0",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "browserFingerprint": true,
  "capabilities": ["mediaAuth"],
  "mediaAuthPaths": ["/key/"],
  "dynamicHosts": {
    "mode": "script",
    "max": 2,
    "includeSubdomains": true
  }
}`
	scriptCode := `
module.exports = {
  categories() {
    let rejectedOwned = false;
    try { host.setDynamicHosts(["owned.demo-site.xyz"]); } catch (e) { rejectedOwned = true; }
    let rejectedTooMany = false;
    try { host.setDynamicHosts(["a.demo-site.xyz", "b.demo-site.xyz", "c.demo-site.xyz"]); } catch (e) { rejectedTooMany = true; }
    const active = host.setDynamicHosts(["www.alpha.demo-site.xyz"]);
    return [{ id: rejectedOwned + "|" + rejectedTooMany, name: active.join(",") + "|" + host.dynamicHosts().join(",") }];
  },
  mediaAuthorization(address) {
    return { header: "X-Auth", value: address };
  },
  rejectMediaAuthorization() {},
};`
	pkgV1 := testModulePackage(t, "", map[string]string{moduleManifest: scriptManifestV1, moduleEntry: scriptCode})
	prepared, err := engine.prepareModule(context.Background(), pkgV1, "", "", false, "", "")
	if err != nil {
		t.Fatal(err)
	}
	if prepared.API != 2 || prepared.DynamicHosts == nil || prepared.DynamicHosts.Mode != "script" || prepared.DynamicHosts.Max != 2 || !prepared.DynamicHosts.IncludeSubdomains || len(prepared.DynamicHosts.Active) != 0 {
		t.Fatalf("prepared dynamicHosts = %+v", prepared.DynamicHosts)
	}
	if _, err := engine.installModule(prepared.Token, false); err != nil {
		t.Fatal(err)
	}

	p, ok := engine.downloader.provider("scriptdyn")
	if !ok {
		t.Fatal("scriptdyn not loaded")
	}
	engine.downloader.RememberSite("scriptdyn", "https://stale.demo-site.xyz")
	categories, err := p.Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "true|true" || categories[0].Name != "www.alpha.demo-site.xyz|www.alpha.demo-site.xyz" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	if site := engine.downloader.PreferredSite("scriptdyn"); site != "" {
		t.Fatalf("stale preferred site was not cleared: %q", site)
	}

	if source := ProviderSourceForURL("https://api.alpha.demo-site.xyz/v1"); source != "scriptdyn" {
		t.Fatalf("ProviderSourceForURL dynamic = %q, want scriptdyn", source)
	}
	browser := engine.downloader.client.Transport.(*huangguoBrowserTransport)
	if source := browser.source(&url.URL{Scheme: "https", Host: "api.alpha.demo-site.xyz"}); source != "scriptdyn" {
		t.Fatalf("browserFingerprint dynamic = %q, want scriptdyn", source)
	}
	authorizer, ok := providerAs[MediaAuthorizer](p)
	if !ok {
		t.Fatal("mediaAuth missing")
	}
	httpsKey, _ := url.Parse("https://api.alpha.demo-site.xyz/key/1")
	httpKey, _ := url.Parse("http://api.alpha.demo-site.xyz/key/1")
	if !authorizer.AuthorizesMedia(httpsKey) || authorizer.AuthorizesMedia(httpKey) {
		t.Fatal("mediaAuth did not follow dynamic host httpsOnly rules")
	}

	listed, err := engine.modules()
	if err != nil {
		t.Fatal(err)
	}
	var found *nativeModuleInfo
	for index := range listed {
		if listed[index].ID == "scriptdyn" {
			found = &listed[index]
			break
		}
	}
	if found == nil || found.DynamicHosts == nil || !slices.Equal(found.DynamicHosts.Active, []string{"www.alpha.demo-site.xyz"}) {
		t.Fatalf("listed module dynamic hosts = %+v", found)
	}

	engine.downloader.loadModules()
	reloaded, ok := engine.downloader.provider("scriptdyn")
	if !ok {
		t.Fatal("scriptdyn missing after reload")
	}
	if !reloaded.(*jsProvider).module.allowsDynamicHost("api.alpha.demo-site.xyz") {
		t.Fatal("dynamic hosts were not restored from disk after reload")
	}

	changedManifest := strings.Replace(scriptManifestV1, `"max": 2`, `"max": 3`, 1)
	pkgChanged := testModulePackage(t, "", map[string]string{moduleManifest: changedManifest, moduleEntry: scriptCode})
	preparedChanged, err := engine.prepareModule(context.Background(), pkgChanged, "", "", false, "", "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(preparedChanged.Token, false); err != nil {
		t.Fatal(err)
	}
	afterChange, _ := engine.downloader.provider("scriptdyn")
	if hosts := afterChange.(*jsProvider).module.dynamicHostsSnapshot(); len(hosts) != 0 {
		t.Fatalf("dynamic hosts survived policy change: %v", hosts)
	}

	if _, err := afterChange.Categories(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	storedPath := engine.downloader.dynamicHostsPath("scriptdyn")
	if _, err := os.Stat(storedPath); err != nil {
		t.Fatalf("persisted dynamic hosts missing: %v", err)
	}
	if _, err := engine.uninstallModule("scriptdyn"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(storedPath); !os.IsNotExist(err) {
		t.Fatalf("persisted dynamic hosts not deleted on uninstall: %v", err)
	}
}

func TestFollowRedirectsValidatedAcrossAllAPIVersions(t *testing.T) {
	var evilHits atomic.Int32
	var allowedAuth atomic.Value
	transport := roundTripFunc(func(request *http.Request) (*http.Response, error) {
		switch request.URL.String() {
		case "https://origin.demo-site.org/to-allowed":
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://mirror.demo-site.org/ok"}, ""), nil
		case "https://mirror.demo-site.org/ok":
			allowedAuth.Store(request.Header.Get("Authorization"))
			return testHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "allowed-ok"), nil
		case "https://origin.demo-site.org/to-evil":
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://evil.other-site.org/steal"}, ""), nil
		case "https://evil.other-site.org/steal":
			evilHits.Add(1)
			return testHTTPResponse(request, http.StatusOK, nil, "stolen"), nil
		default:
			return testHTTPResponse(request, http.StatusNotFound, nil, "not found"), nil
		}
	})

	downloader := &Downloader{
		cfg:           Config{Retries: 1},
		client:        &http.Client{Transport: transport},
		limiter:       newRequestLimiter(3, 0),
		providerHosts: map[string]string{},
	}

	directory := writeTestModule(t, `{"id":"v1redir","name":"旧版跳转","runtime":"js","api":1,"adult":false,"hosts":["origin.demo-site.org","mirror.demo-site.org"]}`, `
module.exports = {
  categories() {
    const ok = host.fetch({
      url: "https://origin.demo-site.org/to-allowed",
      followRedirects: true,
      headers: { Authorization: "Bearer secret" },
    });
    const textOk = host.fetchText({ url: "https://origin.demo-site.org/to-allowed" });
    return [{ id: ok.body + "|" + ok.url, name: textOk.body + "|" + textOk.url }];
  },
  catalogPage(page, category) {
    if (category === "fetch") {
      host.fetch({ url: "https://origin.demo-site.org/to-evil", followRedirects: true });
    } else {
      host.fetchText({ url: "https://origin.demo-site.org/to-evil" });
    }
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(downloader)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "allowed-ok|https://mirror.demo-site.org/ok" || categories[0].Name != "allowed-ok|https://mirror.demo-site.org/ok" {
		t.Fatalf("allowed redirects = %+v, %v", categories, err)
	}
	if auth, _ := allowedAuth.Load().(string); auth != "" {
		t.Fatalf("cross-host redirect leaked Authorization: %q", auth)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "fetch"); err == nil || !strings.Contains(err.Error(), "evil.other-site.org") {
		t.Fatalf("v1 fetch redirect to undeclared host error = %v", err)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "fetchText"); err == nil || !strings.Contains(err.Error(), "evil.other-site.org") {
		t.Fatalf("v1 fetchText redirect to undeclared host error = %v", err)
	}
	if evilHits.Load() != 0 {
		t.Fatalf("undeclared redirect target was contacted %d times", evilHits.Load())
	}
}

func TestPublicNetworkOnlyFakeIP(t *testing.T) {
	const host = "raw.githubusercontent.com"
	for _, tc := range []struct {
		name     string
		answers  []string
		wantDial string
	}{
		{"system DNS", []string{"198.18.1.11"}, "198.18.1.11:443"},
		{"mapped IPv4", []string{"::ffff:198.19.1.2"}, "198.19.1.2:443"},
		{"public and fake", []string{"1.1.1.1", "198.18.1.11"}, "1.1.1.1:443"},
		{"private", []string{"198.18.1.11", "192.168.1.1"}, ""},
		{"loopback", []string{"198.18.1.11", "::1"}, ""},
		{"other reserved", []string{"198.18.1.11", "198.51.100.1"}, ""},
		{"scoped", []string{"::ffff:198.18.1.11%eth0"}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var dialed string
			dial := dialPublicSafeWithLookup(func(_ context.Context, _, address string) (net.Conn, error) {
				dialed = address
				return nil, nil
			}, func(_ context.Context, network, name string) ([]netip.Addr, error) {
				if network != "ip" || name != host {
					t.Fatalf("unexpected lookup: %s %s", network, name)
				}
				var addresses []netip.Addr
				for _, answer := range tc.answers {
					addresses = append(addresses, netip.MustParseAddr(answer))
				}
				return addresses, nil
			})
			_, err := dial(withPublicNetworkOnly(t.Context()), "tcp", host+":443")
			if dialed != tc.wantDial || (err == nil) != (tc.wantDial != "") {
				t.Fatalf("dialed %q, want %q, error: %v", dialed, tc.wantDial, err)
			}
		})
	}
}

func TestFakeIPRejectedAsLiteralAndCDNAddress(t *testing.T) {
	dial := dialPublicSafeContext(func(_ context.Context, _, address string) (net.Conn, error) {
		t.Fatalf("unexpected dial: %s", address)
		return nil, nil
	})
	for _, ip := range []string{"198.18.1.11", "::ffff:198.19.1.2"} {
		address := net.JoinHostPort(ip, "443")
		if _, err := dial(withPublicNetworkOnly(t.Context()), "tcp", address); err == nil {
			t.Errorf("allowed literal %s", ip)
		}
		if validModuleResourceURL("https://" + address + "/index.json") {
			t.Errorf("allowed module URL with %s", ip)
		}
		if validateCDNAddresses([]string{ip}) == nil {
			t.Errorf("allowed CDN address %s", ip)
		}
	}
}

func TestPublicNetworkOnlyBlocksPrivateDialAndAllowsConfiguredProxy(t *testing.T) {
	var directHits atomic.Int32
	localTarget := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		directHits.Add(1)
		_, _ = writer.Write([]byte("secret-local"))
	}))
	defer localTarget.Close()

	directClient := &http.Client{Transport: newCoreTransport(nil, false)}
	request, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, localTarget.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	if response, err := directClient.Do(request); err == nil {
		response.Body.Close()
		t.Fatal("publicNetworkOnly allowed direct request to 127.0.0.1")
	}
	if directHits.Load() != 0 {
		t.Fatalf("local target was hit %d times", directHits.Load())
	}

	var mu sync.Mutex
	var proxiedHosts []string
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		mu.Lock()
		proxiedHosts = append(proxiedHosts, request.Host)
		mu.Unlock()
		_, _ = writer.Write([]byte("via-proxy"))
	}))
	defer proxyServer.Close()

	proxyURL, err := url.Parse(proxyServer.URL)
	if err != nil {
		t.Fatal(err)
	}
	proxiedClient := &http.Client{Transport: newCoreTransport(http.ProxyURL(proxyURL), false)}

	publicReq, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, "http://alpha.demo-site.xyz/ping", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := proxiedClient.Do(publicReq)
	if err != nil {
		t.Fatalf("proxied public dynamic host failed: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "via-proxy" {
		t.Fatalf("proxied response = %q", string(body))
	}

	privateViaProxyReq, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, "http://127.0.0.1/admin", nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp, err := proxiedClient.Do(privateViaProxyReq); err == nil {
		resp.Body.Close()
		t.Fatal("private IP target was allowed through proxy")
	}

	mu.Lock()
	defer mu.Unlock()
	if !slices.Equal(proxiedHosts, []string{"alpha.demo-site.xyz"}) {
		t.Fatalf("proxied hosts = %v", proxiedHosts)
	}
}

func TestDiscoveredModeResolveRedirectsRecordsTarget(t *testing.T) {
	directory := writeTestModule(t, `{
  "id": "rdisc",
  "name": "跳转发现",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "dynamicHosts": {
    "mode": "discovered",
    "sources": ["nav.demo-site.org"]
  }
}`, `
module.exports = {
  categories() {
    const resolved = host.resolveRedirects(["https://nav.demo-site.org/enter"]);
    const active = host.setDynamicHosts(["resolved.demo-site.xyz"]);
    return [{ id: resolved[0], name: active.join(",") }];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{
		resolveRedirect: func(_ context.Context, raw string) (string, error) {
			return "https://resolved.demo-site.xyz/home", nil
		},
	}
	categories, err := module.provider(host).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "https://resolved.demo-site.xyz/home" || categories[0].Name != "resolved.demo-site.xyz" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
}

func TestModuleIndexPrefersHigherAPIAndSupportsV1V2(t *testing.T) {
	hash := strings.Repeat("a", 64)
	raw, err := json.Marshal(map[string]any{
		"format": moduleIndexFormat,
		"modules": []moduleIndexEntry{
			{ID: "alpha", Name: "Alpha v1", Version: "1.9.0", API: 1, Repo: "guoapp-modules/alpha", Tag: "v1.9.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
			{ID: "alpha", Name: "Alpha v2", Version: "2.0.0", API: 2, Repo: "guoapp-modules/alpha", Tag: "v2.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
			{ID: "legacy", Name: "Legacy", Version: "1.0.0", API: 1, Repo: "guoapp-modules/legacy", Tag: "v1.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
			{ID: "future", Name: "Future", Version: "3.0.0", API: moduleAPIVersion + 1, Repo: "guoapp-modules/future", Tag: "v3.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	entries, err := parseModuleIndex(raw)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 2 || entries[0].ID != "alpha" || entries[0].API != 2 || entries[0].Version != "2.0.0" || entries[1].ID != "legacy" || entries[1].API != 1 {
		t.Fatalf("entries = %+v", entries)
	}
}

func TestCloudUpdateSelectsHighestSupportedAPISlotAndChecksMismatch(t *testing.T) {
	hash := strings.Repeat("b", 64)
	rawBoth, err := json.Marshal(managedModuleManifest{
		Format: managedModuleFormat,
		APIs: map[string]managedModuleRelease{
			"1": {Version: "1.5.0", SHA256: hash, Sig: "c2ln", Path: "m-1.5.0.zip"},
			"2": {Version: "2.0.0", SHA256: hash, Sig: "c2ln", Path: "m-2.0.0.zip"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	release, selectedAPI, found, err := parseManagedModuleRelease(rawBoth)
	if err != nil || !found || selectedAPI != 2 || release.Version != "2.0.0" {
		t.Fatalf("selected both = %+v, api=%d, found=%v, err=%v", release, selectedAPI, found, err)
	}

	rawV1Only, err := json.Marshal(managedModuleManifest{
		Format: managedModuleFormat,
		APIs: map[string]managedModuleRelease{
			"1": {Version: "1.5.0", SHA256: hash, Sig: "c2ln", Path: "m-1.5.0.zip"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	release, selectedAPI, found, err = parseManagedModuleRelease(rawV1Only)
	if err != nil || !found || selectedAPI != 1 || release.Version != "1.5.0" {
		t.Fatalf("selected v1 fallback = %+v, api=%d, found=%v, err=%v", release, selectedAPI, found, err)
	}

	rawFutureOnly, err := json.Marshal(managedModuleManifest{
		Format: managedModuleFormat,
		APIs: map[string]managedModuleRelease{
			"3": {Version: "3.0.0", SHA256: hash, Sig: "c2ln", Path: "m-3.0.0.zip"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, found, err := parseManagedModuleRelease(rawFutureOnly); err != nil || found {
		t.Fatalf("future slot unexpectedly matched: found=%v, err=%v", found, err)
	}
}

func TestDynamicHostsDirectoryIgnoredByModuleScanner(t *testing.T) {
	dataDir := t.TempDir()
	engine := &nativeEngine{
		downloader:     &Downloader{cfg: Config{dataDir: dataDir}},
		cacheDirectory: t.TempDir(),
	}
	dynDir := filepath.Join(engine.downloader.moduleRoot(), dynamicHostsDirectory)
	if err := os.MkdirAll(dynDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dynDir, "ghost.json"), []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}
	items, err := engine.modules()
	if err != nil || len(items) != 0 {
		t.Fatalf("modules() exposed hidden dynamic hosts directory: %+v, %v", items, err)
	}
}
