package core

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
	"time"
)

const originManifest = `{"id":"origincheck","name":"test","api":2,"version":"1.0.0","adult":false,"runtime":"js","hosts":["nav.demo-site.org"],"dynamicHosts":{"mode":"discovered","sources":["nav.demo-site.org"]},"capabilities":["catalogState"],"indexUrl":"https://fake.example.org/","bundled":true}`
const originCode = `let state = null;
module.exports = {
  catalogState() { return state; },
  restoreCatalogState(value) { state = value; },
  save() { host.saveState("token", "secret"); host.setDynamicHosts(["one.demo-site.xyz"]); return true; },
  read() { return [host.loadState("token"),host.dynamicHosts().join(","),host.preferredSite()]; }
};`

func originEngine(t *testing.T) *nativeEngine {
	t.Helper()
	previous := bundledModules
	bundledModules = fstest.MapFS{}
	t.Cleanup(func() { bundledModules = previous })
	index := testIndexJSON(t, testIndexEntry("origincheck", originManifest, originCode))
	engine := newIndexTestEngine(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
		switch req.URL.String() {
		case testIndexA, testIndexB:
			return testHTTPResponse(req, 200, nil, index), nil
		case "https://raw.githubusercontent.com/owner/repo/v1.0.0/manifest.json":
			return testHTTPResponse(req, 200, nil, originManifest), nil
		case "https://raw.githubusercontent.com/owner/repo/v1.0.0/main.js":
			return testHTTPResponse(req, 200, nil, originCode), nil
		default:
			t.Fatalf("unexpected request %v", req.URL)
			return nil, nil
		}
	}))
	t.Cleanup(func() { _, _ = engine.uninstallModule("origincheck") })
	return engine
}

func TestModuleSourceChangeAndCredentialIsolation(t *testing.T) {
	ctx := context.Background()
	engine := originEngine(t)
	d := engine.downloader
	const id = "origincheck"
	manual := testModulePackage(t, "", map[string]string{moduleManifest: originManifest, moduleEntry: originCode, moduleSourceFile: `{"indexUrl":"https://fake.example.org/","stateId":"00000000000000000000000000000000"}`})
	a, b := testStore(t, engine, testIndexA)[0], testStore(t, engine, testIndexB)[0]
	install := func(entry moduleIndexEntry, previous string, installed bool) *jsProvider {
		t.Helper()
		var info nativeModuleInfo
		var err error
		if entry.IndexURL == "" {
			info, err = engine.prepareModule(ctx, manual, "", "", false, "", "")
		} else {
			info, err = prepareIndexEntry(engine, entry)
		}
		if err != nil || info.Bundled || info.Installed != installed || info.IndexURL != entry.IndexURL || info.PreviousIndexURL != previous || (installed && info.Previous != "1.0.0") {
			t.Fatalf("preview: %+v, %v", info, err)
		}
		change := installed && previous != entry.IndexURL
		if change {
			if _, err := engine.installModule(info.Token, false); err == nil || !strings.Contains(err.Error(), "需要确认") {
				t.Fatalf("missing confirmation: %v", err)
			}
		}
		if _, err := engine.installModule(info.Token, change); err != nil {
			t.Fatal(err)
		}
		items, err := engine.modules()
		if err != nil || len(items) != 1 || items[0].IndexURL != entry.IndexURL || items[0].Bundled {
			t.Fatalf("modules: %+v %v", items, err)
		}
		p, _ := d.provider(id)
		return p.(*jsProvider)
	}
	assertState := func(p *jsProvider, want [3]string, wantCatalog string) {
		t.Helper()
		var got [3]string
		if err := p.call(ctx, "read", &got); err != nil || got != want || string(p.CatalogState()) != wantCatalog {
			t.Fatalf("read %q, catalog %s, err %v", got, p.CatalogState(), err)
		}
	}
	first := install(moduleIndexEntry{}, "", false)
	if first.module.origin.StateID == strings.Repeat("0", 32) {
		t.Fatal("package supplied state key")
	}
	p := install(a, "", true)
	p.module.recordDiscoveredHosts("one.demo-site.xyz")
	var ok bool
	if err := p.call(ctx, "save", &ok); err != nil || !ok {
		t.Fatalf("save: %v", err)
	}
	p.module.recordDiscoveredHosts("two.demo-site.xyz")
	d.RememberSite(id, "https://one.demo-site.xyz")
	const saved = `{"cookie":"secret"}`
	p.RestoreCatalogState(json.RawMessage(saved))
	engine.commitProviderStateLocked(id)
	if err := engine.writeProviderStatesLocked(); err != nil {
		t.Fatal(err)
	}
	before := install(a, testIndexA, true)
	assertState(before, [3]string{"secret", "one.demo-site.xyz", "https://one.demo-site.xyz"}, saved)
	if len(before.module.discoveredHostsSnapshot()) == 0 {
		t.Fatal("same source lost discovery state")
	}
	lazy, err := readModuleManifest(filepath.Join(d.moduleRoot(), id))
	if err != nil {
		t.Fatal(err)
	}
	after := install(b, testIndexA, true)
	if _, err := lazy.compiledProgram(); err == nil {
		t.Fatal("old instance compiled the new source")
	}
	d.RememberSite(before.module.stateKey(), "https://late.demo-site.xyz")
	assertState(after, [3]string{}, "")
	if len(after.module.discoveredHostsSnapshot()) != 0 || after.module.stateKey() == before.module.stateKey() {
		t.Fatal("source carried over discovery or storage")
	}
	if err := before.call(ctx, "save", &ok); err == nil {
		t.Fatal("old source overwrote dynamic hosts after replacement")
	}
	d.loadModules()
	engine.restoreProviderStates(nativeCatalogDisk{})
	reloaded, _ := d.provider(id)
	assertState(reloaded.(*jsProvider), [3]string{}, "")
	if reloaded.(*jsProvider).module.origin.IndexURL != testIndexB {
		t.Fatal("lost repository on restart")
	}
	assertState(install(moduleIndexEntry{}, testIndexB, true), [3]string{}, "")
	if _, err := engine.uninstallModule(id); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(d.moduleRoot(), id, moduleSourceFile)); !os.IsNotExist(err) {
		t.Fatal("source record remained after uninstall")
	}
	assertState(install(a, "", false), [3]string{}, "")
}

func TestLegacyModuleAndStalePreviews(t *testing.T) {
	engine := originEngine(t)
	d := engine.downloader
	const id = "origincheck"
	if err := d.writeModuleLocked(id, []byte(originManifest), []byte(originCode)); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	items, err := engine.modules()
	if err != nil || len(items) != 1 || items[0].IndexURL != "" || items[0].Bundled {
		t.Fatalf("legacy modules: %+v %v", items, err)
	}
	entry := testStore(t, engine, testIndexA)[0]
	preview := func() string {
		t.Helper()
		info, err := prepareIndexEntry(engine, entry)
		if err != nil || !info.Installed || info.PreviousIndexURL != "" {
			t.Fatalf("legacy preview: %+v %v", info, err)
		}
		return info.Token
	}
	token := preview()
	if _, err := engine.installModule(token, false); err == nil {
		t.Fatal("legacy source changed without confirmation")
	}
	expired := engine.modulePreviews[token]
	expired.expires = time.Now().Add(-time.Minute)
	engine.modulePreviews[token] = expired
	if _, err := engine.installModule(token, true); err == nil {
		t.Fatal("expired preview")
	}
	token = preview()
	replaced, err := zipModuleFiles([]byte(originManifest), []byte(`module.exports = {};`))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip"), replaced, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(token, true); err == nil {
		t.Fatal("modified preview")
	}
	token = preview()
	if err := os.WriteFile(filepath.Join(d.moduleRoot(), id, moduleEntry), []byte(`module.exports = {};`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(token, true); err == nil {
		t.Fatal("same version with different code")
	}
	token = preview()
	if _, err := engine.uninstallModule(id); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(token, true); err == nil {
		t.Fatal("preview survived uninstall")
	}
}

func TestModuleSourceCannotImpersonateBundled(t *testing.T) {
	engine := originEngine(t)
	previous := bundledModules
	bundledModules = fstest.MapFS{"builtin/manifest.json": {Data: []byte(strings.Replace(originManifest, "origincheck", "builtin", 1))}, "builtin/main.js": {Data: []byte(originCode)}}
	t.Cleanup(func() { bundledModules = previous })
	ctx := context.Background()
	for _, replacement := range []string{`"id":"hongguo"`, `"id":"builtin"`, `"id":"other","aliases":[" HongGuo "]`, `"id":"other","aliases":["builtin"]`, `"id":"other","hostSuffixes":["guo"]`} {
		pkg := testModulePackage(t, "", map[string]string{moduleManifest: strings.Replace(originManifest, `"id":"origincheck"`, replacement, 1), moduleEntry: originCode})
		if _, err := engine.prepareModule(ctx, pkg, "", "", false, "", ""); err == nil {
			t.Fatalf("accepted %s", replacement)
		}
		if _, err := engine.prepareModule(ctx, pkg, "", "builtin", true, "", ""); err == nil {
			t.Fatal("mixed local and bundled input")
		}
	}
	if _, err := engine.prepareModule(ctx, "", "", "builtin", true, testIndexA, "fake"); err == nil {
		t.Fatal("mixed bundled and remote input")
	}
	if _, err := engine.prepareModule(ctx, "", "", "missing", true, "", ""); err == nil {
		t.Fatal("missing built-in")
	}
	info, err := prepareIndexEntry(engine, testStore(t, engine, testIndexA)[0])
	if err != nil {
		t.Fatal(err)
	}
	bundledModules = fstest.MapFS{"origincheck/manifest.json": {Data: []byte(originManifest)}, "origincheck/main.js": {Data: []byte(originCode)}}
	if _, err := engine.installModule(info.Token, true); err == nil {
		t.Fatal("did not recheck reserved IDs at install")
	}
}
