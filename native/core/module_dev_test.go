package core

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInspectHTMLSummarizesPage(t *testing.T) {
	page := `<!doctype html><html><head><title>示例站点</title>
<meta name="description" content="演示"><script src="/app.js"></script></head>
<body><a class="video-item" href="/v/1">第一集</a>
<a href="https://cdn.example.com/v/2">第二集</a>
<img data-src="/cover/1.jpg" alt="封面">
<script>var player = { url: "https://cdn.example.com/hls/index.m3u8" };</script>
<script type="application/ld+json">{"@type":"Movie","name":"示例","description":"简介"}</script>
</body></html>`
	summary := inspectHTML(page, "https://example.com/")
	if summary["title"] != "示例站点" {
		t.Fatalf("title = %v", summary["title"])
	}
	meta, _ := summary["meta"].(map[string]string)
	if meta["description"] != "演示" {
		t.Fatalf("meta = %v", meta)
	}
	links, _ := summary["links"].([]map[string]string)
	if len(links) != 2 {
		t.Fatalf("links = %v", links)
	}
	if links[0]["href"] != "https://example.com/v/1" {
		t.Fatalf("relative link = %v", links[0])
	}
	images, _ := summary["images"].([]map[string]string)
	if len(images) != 1 || images[0]["src"] != "https://example.com/cover/1.jpg" {
		t.Fatalf("images = %v", images)
	}
	media, _ := summary["media"].([]string)
	if len(media) != 1 || !strings.HasSuffix(media[0], "index.m3u8") {
		t.Fatalf("media = %v", media)
	}
	jsonLd, _ := summary["jsonLd"].([]any)
	if len(jsonLd) != 1 {
		t.Fatalf("jsonLd = %v", jsonLd)
	}
}

func TestSiteFetchReturnsBodyAndStatus(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("X-Test", "yes")
		_, _ = writer.Write([]byte("hello " + request.URL.Path))
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{client: &http.Client{}}}
	result, err := engine.siteFetch(nativeInput{URL: server.URL + "/page"})
	if err != nil {
		t.Fatal(err)
	}
	payload, ok := result.(map[string]any)
	if !ok {
		t.Fatalf("result = %T", result)
	}
	if payload["status"] != 200 || payload["body"] != "hello /page" {
		t.Fatalf("payload = %v", payload)
	}
}

const draftCategoriesScript = `
module.exports = {
  categories() { return [{ id: 'all', name: '全部' }]; },
  catalogPage(page, category) {
    return { items: [{ id: host.dramaId('a'), sourceId: 'a', source: host.source, title: '示例', cover: '', episodes: 1 }], hasMore: false };
  },
  detail(sourceId) {
    return {
      drama: { id: host.dramaId(sourceId), source: host.source, sourceId, title: '示例' },
      chapters: [{ id: host.chapterId(sourceId, '1'), source: host.source, title: '播放', videoUrl: 'https://cdn.example.com/hls/index.m3u8' }],
    };
  },
  resolveMedia(task) { return { url: task.chapter.videoUrl }; },
};
`

func TestModuleProbeDraftDoesNotInstall(t *testing.T) {
	dataDir := t.TempDir()
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: dataDir}}}
	manifest := `{"id":"example","name":"示例","version":"0.1.0","runtime":"js","api":1,"adult":true,"hosts":["example.com"],"capabilities":["search"]}`
	result, err := engine.moduleProbe(nativeInput{
		Manifest: manifest,
		Script:   draftCategoriesScript,
		Command:  "verify",
	})
	if err != nil {
		t.Fatal(err)
	}
	payload, ok := result.(map[string]any)
	if !ok {
		t.Fatalf("result = %T", result)
	}
	if payload["categories"] == nil || payload["catalog"] == nil || payload["playback"] == nil {
		t.Fatalf("verify = %v", payload)
	}
	if _, err := os.Stat(filepath.Join(dataDir, "modules", "example")); !os.IsNotExist(err) {
		t.Fatalf("草稿不应写入正式模块目录")
	}
	matches, _ := filepath.Glob(filepath.Join(dataDir, moduleStatePrefix+"mcp-draft-*"))
	if len(matches) != 0 {
		t.Fatalf("草稿状态未清理：%v", matches)
	}
}

func TestAllowedAddressDraftPermitsUndeclaredHosts(t *testing.T) {
	module := &jsModule{manifest: ModuleManifest{Hosts: []string{"declared.example"}}, draft: true, hostsUsed: map[string]bool{}}
	provider := &jsProvider{module: module}
	if err := provider.allowedAddress("https://cdn.example.com/a"); err != nil {
		t.Fatal(err)
	}
	if hosts := module.UsedHosts(); len(hosts) != 1 || hosts[0] != "cdn.example.com" {
		t.Fatalf("hostsUsed = %v", hosts)
	}
	if err := provider.allowedAddress("https://declared.example/a"); err != nil {
		t.Fatal(err)
	}
	module.draft = false
	if err := provider.allowedAddress("https://other.example/a"); err == nil {
		t.Fatal("非草稿不应放行未声明域名")
	}
}

func TestDraftProbeReturnsUndeclaredHosts(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("ok"))
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: &http.Client{}}}
	script := `
module.exports = {
  categories() {
    host.fetch({ method: 'GET', url: '` + server.URL + `' });
    return [{ id: 'all', name: '全部' }];
  },
  catalogPage() { return { items: [], hasMore: false }; },
};
`
	manifest := `{"id":"draft","name":"草稿","version":"0.0.1","runtime":"js","api":1,"adult":false,"hosts":[],"capabilities":[]}`
	result, err := engine.moduleProbe(nativeInput{Manifest: manifest, Script: script, Command: "categories"})
	if err != nil {
		t.Fatal(err)
	}
	payload, ok := result.(map[string]any)
	if !ok {
		t.Fatalf("result = %T", result)
	}
	hosts, _ := payload["hostsUsed"].([]string)
	if len(hosts) != 1 || hosts[0] != "127.0.0.1" {
		t.Fatalf("hostsUsed = %v", payload["hostsUsed"])
	}
}

func TestProviderRequestQueryKeepsKeysOnly(t *testing.T) {
	got := providerRequestQuery("https://a.example/x?token=secret&page=2")
	if strings.Contains(got, "secret") {
		t.Fatalf("查询参数值未脱敏：%s", got)
	}
	if got != "page&token" {
		t.Fatalf("查询参数名 = %s", got)
	}
}
