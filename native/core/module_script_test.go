package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type moduleTestHost struct {
	Host
	requests        []HTTPRequest
	state           map[string][]byte
	resolveRedirect func(context.Context, string) (string, error)
}

func (host *moduleTestHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	return HTTPResponse{Status: 200, Header: map[string][]string{"X-Test": {"yes"}}, Body: []byte("pong " + string(request.Body)), URL: request.URL}, nil
}

func (host *moduleTestHost) ResolveRedirect(ctx context.Context, raw string) (string, error) {
	if host.resolveRedirect != nil {
		return host.resolveRedirect(ctx, raw)
	}
	return raw, nil
}

func (host *moduleTestHost) LoadState(name string) ([]byte, error) { return host.state[name], nil }

func (host *moduleTestHost) SaveState(name string, data []byte) error {
	host.state[name] = data
	return nil
}

func writeTestModule(t *testing.T, manifest, code string) string {
	t.Helper()
	directory := t.TempDir()
	if err := os.WriteFile(filepath.Join(directory, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleEntry), []byte(code), 0o600); err != nil {
		t.Fatal(err)
	}
	return directory
}

func TestCategoryChildrenDispatchAndDiskCache(t *testing.T) {
	directory := writeTestModule(t, `{"id":"childcatalog","name":"二级分类","runtime":"js","api":2,"version":"1.0.0","adult":false}`, `
module.exports = {
 categories(force) {
   const items=[
     {id:"movie",name:"电影",children:[{id:"movie_action",name:" 动作 ",children:[{id:"deep",name:"三级"}]},{id:"series",name:"冲突"},{id:"bad|id",name:"非法"},{id:"local:x",name:"本地"},{id:"app:recommend",name:"推荐"},{id:"blank",name:" "}]},
     {id:"series",name:"剧集",children:[{id:"show_action",name:"动作"},{id:"movie_action",name:"重复"}]},
     {id:"plain",name:"单级"}
   ];
   return force ? {items:items,incomplete:true} : items;
 },
 validCategory(id){return ["movie","series","movie_action","show_action","plain"].includes(id);},
 catalogPage(page,id){return {items:[{id:host.dramaId(id+page),title:id+page}],hasMore:page<3};},
 detail(){return {drama:{id:host.dramaId("x"),title:"x"},chapters:[]};},
 resolveMedia(){return {url:"https://example.invalid/a.mp4"};}
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	provider := module.provider(&moduleTestHost{})
	descriptor := module.descriptor()
	Register(descriptor, func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(descriptor.ID) })
	d := &Downloader{providers: map[string]Provider{descriptor.ID: provider}}
	cache := t.TempDir()
	engine := &nativeEngine{downloader: d, cacheDirectory: cache, directory: directory}
	defer engine.cancelPendingCatalogFlush()
	check := func(items []Category, err error) {
		t.Helper()
		if err != nil || len(items) != 4 || len(items[1].Children) != 1 || len(items[2].Children) != 1 || items[1].Children[0] != (CategoryChild{ID: "movie_action", Name: "动作"}) || items[2].Children[0].ID != "show_action" || len(items[3].Children) != 0 {
			t.Fatalf("categories=%+v err=%v", items, err)
		}
	}
	check(engine.nativeCategories(t.Context(), descriptor.ID, true))
	if len(engine.categoryOptions) != 0 {
		t.Fatal("partial results cached")
	}
	check(engine.nativeCategories(t.Context(), descriptor.ID, false))
	engine.cancelPendingCatalogFlush()
	if err := engine.writeCatalogDiskLocked(); err != nil {
		t.Fatal(err)
	}
	reloaded := &nativeEngine{downloader: d, cacheDirectory: cache, directory: directory}
	reloaded.loadCatalogCache()
	check(reloaded.categoryOptions[descriptor.ID], nil)
	if !ValidNativeCategory(descriptor.ID, "movie_action") || ValidNativeSearchCategory(descriptor.ID, "movie_action") || ValidNativeCategory(descriptor.ID, "deep") {
		t.Fatal("category validation changed")
	}
}

func TestExampleModuleServesCatalog(t *testing.T) {
	module, err := readModule(filepath.Join("..", "module_example", "jsexample"))
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 2 || categories[0].ID != "romance" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(categories[0].Children) != 2 || !module.validCategory("romance_modern") {
		t.Fatalf("example children: %+v", categories)
	}
	children, more, err := p.CatalogPage(ctx, 2, categories[0].Children[0].ID)
	if err != nil || !more || len(children) != 12 || children[0].ID != "jsexample:romance_modern-13" {
		t.Fatalf("child catalog: %+v %v", children, err)
	}
	dramas, more, err := p.CatalogPage(ctx, 1, "suspense")
	if err != nil || !more || len(dramas) != 12 || dramas[0].ID != "jsexample:suspense-1" || dramas[0].Source != "jsexample" {
		t.Fatalf("catalog page = %d items, more %v, first %+v, %v", len(dramas), more, dramas[:min(1, len(dramas))], err)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "missing"); err == nil || !strings.Contains(err.Error(), "没有分类") {
		t.Fatalf("unknown category error = %v", err)
	}
	drama, chapters, err := p.Detail(ctx, "romance-3")
	if err != nil || drama.SourceID != "romance-3" || len(chapters) != 8 || chapters[7].ID != "jsexample:romance-3:8" || chapters[7].EpisodeString(0) != "8" {
		t.Fatalf("detail = %+v, %d chapters, %v", drama, len(chapters), err)
	}
	if _, err := p.ResolveMedia(ctx, Task{}); err == nil || !strings.Contains(err.Error(), "不能播放") {
		t.Fatalf("resolve media error = %v", err)
	}
	if !module.descriptor().ValidCategory("romance") || module.descriptor().ValidCategory("missing") {
		t.Fatal("validCategory did not follow the module")
	}
	searcher, ok := providerAs[Searcher](p)
	if !ok {
		t.Fatal("declared search capability is missing")
	}
	if found, _, err := searcher.Search(ctx, 1, "x"); err != nil || len(found) != 12 {
		t.Fatalf("search = %d items, %v", len(found), err)
	}
}

func TestModuleHostFetchKeepsBinaryBodies(t *testing.T) {
	directory := writeTestModule(t, `{"id":"binarytest","name":"二进制测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ method: "POST", url: "https://api.example.invalid/raw", body: new Uint8Array([255, 0, 128]), binary: true });
    const packed = host.gunzip(host.gzip(response.body));
    return [{ id: host.hexEncode(response.body), name: host.hexEncode(packed) }];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	categories, err := module.provider(host).Categories(context.Background(), false)
	want := "706f6e6720ff0080"
	if err != nil || len(categories) != 1 || categories[0].ID != want || categories[0].Name != want {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(host.requests) != 1 || string(host.requests[0].Body) != "\xff\x00\x80" {
		t.Fatalf("requests = %+v", host.requests)
	}
}

func TestModuleHostRestrictsFetchAndIsolatesState(t *testing.T) {
	directory := writeTestModule(t, `{"id":"hosttest","name":"宿主测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid","*.cdn.example.invalid"]}`, `
module.exports = {
  categories() {
    host.saveState("token", "abc");
    const response = host.fetch({ method: "POST", url: "https://api.example.invalid/ping", headers: { "X-A": "1" }, body: "ping" });
    return [{ id: host.loadState("token"), name: response.body + " " + response.status + " " + response.headers["X-Test"][0] }];
  },
  catalogPage(page, category) {
    host.fetch({ url: category });
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "abc" || categories[0].Name != "pong ping 200 yes" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(host.requests) != 1 || host.requests[0].Method != "POST" || host.requests[0].Header["X-A"] != "1" {
		t.Fatalf("requests = %+v", host.requests)
	}
	if string(host.state["module-hosttest-token"]) != "abc" {
		t.Fatalf("state keys = %v", host.state)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "https://a.cdn.example.invalid/x"); err != nil {
		t.Fatalf("wildcard host rejected: %v", err)
	}
	for _, address := range []string{"https://evil.invalid/x", "https://cdn.example.invalid/x", "https://api.example.invalid.evil.invalid/x", "file:///etc/passwd"} {
		if _, _, err := p.CatalogPage(ctx, 1, address); err == nil {
			t.Fatalf("fetch to %s was allowed", address)
		}
	}
	if len(host.requests) != 2 {
		t.Fatalf("host saw %d requests, want 2", len(host.requests))
	}
	if _, ok := providerAs[Searcher](p); ok {
		t.Fatal("undeclared search capability is exposed")
	}
}

func TestModuleCallStopsWithContext(t *testing.T) {
	directory := writeTestModule(t, `{"id":"looptest","name":"循环测试","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  categories(force) {
    if (force) for (;;) {}
    return [];
  },
  detail: async function () {},
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if _, err := p.Categories(ctx, true); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("endless loop error = %v", err)
	}
	if _, err := p.Categories(context.Background(), false); err != nil {
		t.Fatalf("instance unusable after interrupt: %v", err)
	}
	if _, _, err := p.Detail(context.Background(), "x"); err == nil || !strings.Contains(err.Error(), "异步") {
		t.Fatalf("async function error = %v", err)
	}
	if _, _, err := p.CatalogPage(context.Background(), 1, ""); err == nil || !strings.Contains(err.Error(), "未导出") {
		t.Fatalf("missing export error = %v", err)
	}
}

func TestModuleAccountAndLoginError(t *testing.T) {
	directory := writeTestModule(t, `{"id":"accounttest","name":"账号测试","runtime":"js","api":1,"adult":false,"capabilities":["account"]}`, `
module.exports = {
  account(command, payload) {
    return host.exclusive(() => ({ command, name: payload ? payload.name : "" }));
  },
  detail() {
    const failure = new Error("需要登录");
    failure.loginRequired = true;
    throw failure;
  },
  categories() {
    return host.exclusive(() => { throw new Error("临界区出错"); });
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	account, ok := providerAs[AccountProvider](p)
	if !ok {
		t.Fatal("declared account capability is missing")
	}
	result, err := account.Account(context.Background(), "login", []byte(`{"name":"neko"}`))
	if row, _ := result.(map[string]any); err != nil || row["command"] != "login" || row["name"] != "neko" {
		t.Fatalf("account = %v, %v", result, err)
	}
	if result, err := account.Account(context.Background(), "", nil); err != nil || result.(map[string]any)["name"] != "" {
		t.Fatalf("account status = %v, %v", result, err)
	}
	if _, _, err := p.Detail(context.Background(), "x"); !errors.Is(err, ErrSourceLogin) || err.Error() != "需要登录" {
		t.Fatalf("login error = %v", err)
	}
	if _, err := p.Categories(context.Background(), false); err == nil || !strings.Contains(err.Error(), "临界区出错") {
		t.Fatalf("exclusive error = %v", err)
	}
	if _, err := account.Account(context.Background(), "again", nil); err != nil {
		t.Fatalf("exclusive lock was not released: %v", err)
	}
}

func TestModuleSourceUnavailableError(t *testing.T) {
	directory := writeTestModule(t, `{"id":"unavailabletest","name":"不可用测试","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  detail() {
    const failure = new Error("剧集已下架或不存在");
    failure.sourceUnavailable = true;
    throw failure;
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	_, _, err = module.provider(&moduleTestHost{}).Detail(context.Background(), "x")
	if !errors.Is(err, ErrSourceUnavailable) || err.Error() != "剧集已下架或不存在" {
		t.Fatalf("unavailable error = %v", err)
	}
}

type moduleStatusHost struct{ moduleTestHost }

func (host *moduleStatusHost) Fetch(context.Context, HTTPRequest) (HTTPResponse, error) {
	return HTTPResponse{Status: 503, Body: []byte(`{"message":"忙"}`), Blocked: true}, errors.New("HTTP 503")
}

func TestModuleFetchErrorCarriesResponse(t *testing.T) {
	directory := writeTestModule(t, `{"id":"statustest","name":"状态测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid"]}`, `
module.exports = {
  categories() {
    try {
      host.fetch({ url: "https://api.example.invalid/x", acceptStatus: [401] });
    } catch (error) {
      return [{ id: String(error.status), name: error.body + " " + error.blocked + " " + error.message }];
    }
    return [];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	categories, err := module.provider(&moduleStatusHost{}).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "503" || categories[0].Name != `{"message":"忙"} true HTTP 503` {
		t.Fatalf("categories = %v, %v", categories, err)
	}
}

func TestPreserveIntegers(t *testing.T) {
	input := `{"id":7701280094358096920,"small":42,"neg":-9007199254740993,"edge":9007199254740991,"float":1.5e3,"text":"12345678901234567890 \"7701280094358096920\"","list":[18446744073709551616,0]}`
	want := `{"id":"7701280094358096920","small":42,"neg":"-9007199254740993","edge":9007199254740991,"float":1.5e3,"text":"12345678901234567890 \"7701280094358096920\"","list":["18446744073709551616",0]}`
	if got := preserveIntegers(input); got != want {
		t.Fatalf("preserveIntegers =\n%s\nwant\n%s", got, want)
	}
}

func TestModuleHostUtilitiesAndOptionalCapabilities(t *testing.T) {
	directory := writeTestModule(t, `{"id":"utiltest","name":"工具测试","runtime":"js","api":1,"adult":false,"capabilities":["search","danmaku","rankings"],
"rankings":[{"id":"util-hot","name":"热榜","description":"说明"}]}`, `
module.exports = {
  categories(force) {
    return force ? { items: [{ id: "a", name: "A" }], incomplete: true } : [{ id: "b", name: "B" }];
  },
  catalogPage(page) {
    return { items: [{ id: host.dramaId("x" + page), title: "x" }], hasMore: false, warning: page > 1 ? "部分失败" : "" };
  },
  search(page, query) {
    const key = host.hexDecode("000102030405060708090a0b0c0d0e0f");
    const sealed = host.aesCbcEncrypt(key, key, host.utf8Encode("0123456789abcdef"));
    host.cacheSet("query", query, 0);
    const parsed = JSON.parse(host.preserveIntegers('{"id":7701280094358096920}'));
    return {
      items: [{ id: host.dramaId(parsed.id), title: [
        host.hexEncode(host.md5("abc")), host.hexEncode(host.sha256(host.utf8Encode("abc"))), host.hexEncode(host.sha512(host.utf8Encode("abc"))), host.base64Encode(sealed),
        host.utf8Decode(host.base64Decode("57qi5p6c")), host.cacheGet("query"), String(host.cacheGet("missing")), String(host.randomBytes(5).length),
        host.resolveUrl("https://a.example/x/y.html", "../z?q=1"),
      ].join("|") }],
      hasMore: true,
      warning: "注意",
    };
  },
  detail() {
    return host.exclusive(() => host.exclusive(() => ({})));
  },
  danmakuIds(task) {
    return task.chapter.videoUrl === "ok" ? { series: "s", video: "v" } : null;
  },
  danmaku(series, video, start, duration) {
    return { episodeId: video, items: [{ id: "1", text: series, timeMs: start }], startMs: start, nextMs: duration, total: 1 };
  },
  rankingPage(board, page) {
    return { items: [{ rank: page, drama: { id: host.dramaId(board), title: board } }], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	ctx := context.Background()
	if categories, err := p.Categories(ctx, true); !errors.Is(err, ErrCategoriesIncomplete) || len(categories) != 1 || categories[0].ID != "a" {
		t.Fatalf("incomplete categories = %v, %v", categories, err)
	}
	if categories, err := p.Categories(ctx, false); err != nil || len(categories) != 1 || categories[0].ID != "b" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if items, _, err := p.CatalogPage(ctx, 2, ""); err == nil || err.Error() != "部分失败" || len(items) != 1 {
		t.Fatalf("catalog warning = %v, %v", items, err)
	}
	searcher, ok := providerAs[WarningSearcher](p)
	if !ok {
		t.Fatal("search capability does not expose warnings")
	}
	items, more, warning, err := searcher.SearchWithWarning(ctx, 1, "红果")
	want := "900150983cd24fb0d6963f7d28e17f72|ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad|ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f|oYSMQruLXhpGrNlYzP7FTw==|红果|红果|null|5|https://a.example/z?q=1"
	if err != nil || !more || warning != "注意" || len(items) != 1 || items[0].Title != want || items[0].ID != "utiltest:7701280094358096920" {
		t.Fatalf("search = %+v, %v, %q, %v", items, more, warning, err)
	}
	if _, _, err := p.Detail(ctx, "x"); err == nil || !strings.Contains(err.Error(), "不可重入") {
		t.Fatalf("nested exclusive error = %v", err)
	}
	danmaku, ok := providerAs[DanmakuProvider](p)
	if !ok {
		t.Fatal("declared danmaku capability is missing")
	}
	if _, _, valid := danmaku.DanmakuIDs(Task{Chapter: Chapter{VideoURL: "no"}}); valid {
		t.Fatal("danmaku ids accepted a rejected task")
	}
	series, video, valid := danmaku.DanmakuIDs(Task{Chapter: Chapter{VideoURL: "ok"}})
	if page, err := danmaku.Danmaku(ctx, series, video, 5, 9); !valid || err != nil || page.Items[0].Text != "s" || page.NextMS != 9 {
		t.Fatalf("danmaku = %+v, %v", page, err)
	}
	boards := module.descriptor().Rankings
	if len(boards) != 1 || boards[0].Source != "utiltest" || boards[0].Name != "热榜" {
		t.Fatalf("boards = %+v", boards)
	}
	ranker, _ := providerAs[Ranker](p)
	if page, err := ranker.RankingPage(ctx, boards[0], 3); err != nil || page.Items[0].Rank != 3 || page.Items[0].Drama.Title != "util-hot" {
		t.Fatalf("ranking = %+v, %v", page, err)
	}
	if _, ok := providerAs[Suggester](p); ok {
		t.Fatal("undeclared suggestions capability is exposed")
	}
}

func TestModuleCryptoAndMediaAuthorization(t *testing.T) {
	directory := writeTestModule(t, `{"id":"cryptotest","name":"加密测试","runtime":"js","api":1,"adult":false,"hosts":["media.example"],
"capabilities":["search","mediaAuth"],"mediaAuthPaths":["/key/"]}`, `
module.exports = {
  categories() { return []; },
  catalogPage() { return { items: [], hasMore: false }; },
  search() {
    const key = host.hexDecode("000102030405060708090a0b0c0d0e0f");
    const plain = host.utf8Decode(host.aesCbcDecrypt(key, key, host.aesCbcEncrypt(key, key, host.utf8Encode("0123456789abcdef"))));
    const nonce = host.hexDecode("000000000000000000000001");
    const sealed = host.aesGcmSeal(key, nonce, "红果", "aad");
    const opened = host.utf8Decode(host.aesGcmOpen(key, nonce, sealed, "aad"));
    let tampered = "accepted";
    try { host.aesGcmOpen(key, nonce, sealed, "other"); } catch (error) { tampered = "rejected"; }
    const left = host.ecdhP256KeyPair(), right = host.ecdhP256KeyPair();
    const agreed = host.hexEncode(host.ecdhP256(left.privateKey, right.publicKey)) === host.hexEncode(host.ecdhP256(right.privateKey, left.publicKey));
    const okm = host.hexEncode(host.hkdfSha256(host.hexDecode("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"),
      host.hexDecode("000102030405060708090a0b0c"), host.hexDecode("f0f1f2f3f4f5f6f7f8f9"), 42));
    return { items: [{ id: host.dramaId("x"), title: [plain, opened, tampered, agreed, left.publicKey.length, okm].join("|") }], hasMore: false };
  },
  detail() { return {}; },
  resolveMedia() { return {}; },
  mediaAuthorization(address, referer) {
    return { header: "X-Token", value: host.cacheGet("token") || address + "|" + referer };
  },
  rejectMediaAuthorization(address, value) {
    host.cacheSet("token", "renewed", 0);
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	ctx := context.Background()
	searcher, _ := providerAs[Searcher](p)
	items, _, err := searcher.Search(ctx, 1, "x")
	want := "0123456789abcdef|红果|rejected|true|65|3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
	if err != nil || len(items) != 1 || items[0].Title != want {
		t.Fatalf("crypto = %+v, %v", items, err)
	}
	authorizer, ok := providerAs[MediaAuthorizer](p)
	if !ok {
		t.Fatal("declared media authorization capability is missing")
	}
	key, _ := url.Parse("https://media.example/key/1")
	for _, raw := range []string{"https://media.example/seg/1.ts", "https://other.example/key/1"} {
		if address, _ := url.Parse(raw); authorizer.AuthorizesMedia(address) {
			t.Fatalf("authorized %s", raw)
		}
	}
	if !authorizer.AuthorizesMedia(key) {
		t.Fatal("declared media path is not authorized")
	}
	if header, value, err := authorizer.MediaAuthorization(ctx, key, "https://media.example/"); err != nil || header != "X-Token" || value != "https://media.example/key/1|https://media.example/" {
		t.Fatalf("authorization = %q %q %v", header, value, err)
	}
	authorizer.RejectMediaAuthorization(key, "old")
	if _, value, err := authorizer.MediaAuthorization(ctx, key, ""); err != nil || value != "renewed" {
		t.Fatalf("renewed authorization = %q %v", value, err)
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1,"adult":false,"capabilities":["mediaAuth"]}`), []byte("")); err == nil {
		t.Fatal("media authorization without paths was accepted")
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1}`), []byte("")); err == nil {
		t.Fatal("manifest without adult was accepted")
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1,"adult":"yes"}`), []byte("")); err == nil {
		t.Fatal("manifest with non-boolean adult was accepted")
	}
}

func TestLoadModulesRegistersAndReplaces(t *testing.T) {
	data := t.TempDir()
	target := filepath.Join(data, moduleDirectory, "jsexample")
	if err := os.CopyFS(target, os.DirFS(filepath.Join("..", "module_example", "jsexample"))); err != nil {
		t.Fatal(err)
	}
	broken := filepath.Join(data, moduleDirectory, "broken")
	if err := os.MkdirAll(broken, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(broken, moduleManifest), []byte(`{"id":"other","name":"x","runtime":"js","api":1,"adult":false}`), 0o600); err != nil {
		t.Fatal(err)
	}
	downloader := &Downloader{cfg: Config{dataDir: data}}
	downloader.loadModules()
	t.Cleanup(func() {
		if err := os.RemoveAll(filepath.Join(data, moduleDirectory)); err != nil {
			t.Fatal(err)
		}
		downloader.loadModules()
	})
	if !nativeSourceAvailable("jsexample") {
		t.Fatal("loaded module is not available")
	}
	if registeredProviderSource("other") || registeredProviderSource("broken") {
		t.Fatal("broken module was registered")
	}
	first, ok := downloader.provider("jsexample")
	if !ok {
		t.Fatal("loaded module has no provider")
	}
	downloader.loadModules()
	second, ok := downloader.provider("jsexample")
	if !ok || second == first {
		t.Fatal("reload did not replace the provider")
	}
}

func TestDownloaderResolveRedirectAndFetchURL(t *testing.T) {
	var externalHits atomic.Int32
	external := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		externalHits.Add(1)
		writer.WriteHeader(http.StatusOK)
	}))
	defer external.Close()

	var seenUA atomic.Value
	origin := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		seenUA.Store(request.Header.Get("User-Agent"))
		switch request.URL.Path {
		case "/sign/1":
			http.Redirect(writer, request, external.URL+"/video/1.ts", http.StatusFound)
		case "/hop1":
			http.Redirect(writer, request, "/hop2", http.StatusFound)
		case "/hop2":
			writer.WriteHeader(http.StatusOK)
		case "/loop":
			http.Redirect(writer, request, "/loop", http.StatusFound)
		case "/badscheme":
			writer.Header().Set("Location", "file:///etc/passwd")
			writer.WriteHeader(http.StatusFound)
		case "/forbidden":
			writer.WriteHeader(http.StatusForbidden)
		case "/fetch-redirect":
			http.Redirect(writer, request, "/fetch-final", http.StatusFound)
		case "/fetch-final":
			_, _ = writer.Write([]byte("ok"))
		default:
			writer.WriteHeader(http.StatusNotFound)
		}
	}))
	defer origin.Close()

	downloader := &Downloader{client: origin.Client()}
	ctx := context.Background()

	got, err := downloader.ResolveRedirect(ctx, origin.URL+"/sign/1")
	if err != nil || got != external.URL+"/video/1.ts" {
		t.Fatalf("cross-host redirect = %q, %v", got, err)
	}
	if externalHits.Load() != 0 {
		t.Fatalf("cross-host redirect probed external target %d times", externalHits.Load())
	}
	if ua, _ := seenUA.Load().(string); ua != UserAgent {
		t.Fatalf("resolve redirect User-Agent = %q, want %q", ua, UserAgent)
	}
	if got, err := downloader.ResolveRedirect(ctx, origin.URL+"/hop1"); err != nil || got != origin.URL+"/hop2" {
		t.Fatalf("same-host redirect = %q, %v", got, err)
	}
	for _, path := range []string{"/forbidden", "/loop", "/badscheme"} {
		if got, err := downloader.ResolveRedirect(ctx, origin.URL+path); err == nil {
			t.Fatalf("%s unexpectedly succeeded with %q", path, got)
		}
	}
	response, err := downloader.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: origin.URL + "/fetch-redirect", FollowRedirects: true})
	if err != nil || response.URL != origin.URL+"/fetch-final" || string(response.Body) != "ok" {
		t.Fatalf("fetch redirect = %+v, %v", response, err)
	}
}

func TestModuleHostResolveRedirectsAndFetchURL(t *testing.T) {
	directory := writeTestModule(t, `{"id":"redirecttest","name":"跳转测试","runtime":"js","api":1,"adult":false,"hosts":["gate.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ url: "https://gate.example.invalid/start" });
    const list = host.resolveRedirects([
      "https://gate.example.invalid/ok",
      "https://gate.example.invalid/fail",
    ]);
    return [{ id: response.url, name: list.join("|") }];
  },
  catalogPage(page, category) {
    if (category === "too-many") {
      const urls = [];
      for (let i = 0; i < 600; i++) urls.push("https://gate.example.invalid/" + i);
      host.resolveRedirects(urls);
    } else {
      host.resolveRedirects([category]);
    }
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{
		resolveRedirect: func(_ context.Context, raw string) (string, error) {
			if strings.HasSuffix(raw, "/ok") {
				return "https://cdn.example.invalid/seg.ts", nil
			}
			return "", errors.New("HTTP 403")
		},
	}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	want := "https://cdn.example.invalid/seg.ts|https://gate.example.invalid/fail"
	if err != nil || len(categories) != 1 || categories[0].ID != "https://gate.example.invalid/start" || categories[0].Name != want {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "https://other.example.invalid/x"); err == nil {
		t.Fatal("undeclared host was allowed in resolveRedirects")
	}
	if _, _, err := p.CatalogPage(ctx, 1, "too-many"); err == nil {
		t.Fatal("oversized redirect batch was allowed")
	}
}

func TestModuleSearchCategoriesValidationAndDispatch(t *testing.T) {
	invalidManifests := []string{
		`{"id":"badsc1","name":"缺搜索能力","runtime":"js","api":1,"adult":false,"searchCategories":[{"id":"novel","name":"小说"}]}`,
		`{"id":"badsc2","name":"重复分类","runtime":"js","api":1,"adult":false,"capabilities":["search"],"searchCategories":[{"id":"novel","name":"小说"},{"id":"novel","name":"小说2"}]}`,
		`{"id":"badsc3","name":"非法标识","runtime":"js","api":1,"adult":false,"capabilities":["search"],"searchCategories":[{"id":"bad|id","name":"非法"}]}`,
	}
	for _, raw := range invalidManifests {
		if _, _, err := parseModuleManifest([]byte(raw)); err == nil {
			t.Fatalf("expected manifest error for %s", raw)
		}
	}

	directory := writeTestModule(t, `{"id":"searchcattest","name":"分类搜索测试","runtime":"js","api":1,"adult":false,"capabilities":["search"],"searchCategories":[{"id":"listen","name":"听书"},{"id":"novel","name":"小说"}]}`, `
module.exports = {
  categories() { return [{ id: "drama", name: "短剧" }]; },
  validCategory(category) { return category === "drama"; },
  catalogPage() { return { items: [], hasMore: false }; },
  search(page, query, category) {
    return {
      items: [{ id: host.dramaId(query + ":" + (category || "all")), title: String(arguments.length) + ":" + (category || "all") }],
      hasMore: false,
      warning: category ? "cat:" + category : "",
    };
  },
  detail() { return { drama: { id: host.dramaId("x"), title: "x" }, chapters: [] }; },
  resolveMedia() { return { url: "https://example.invalid/a.mp4" }; },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	descriptor := module.descriptor()
	if len(descriptor.SearchCategories) != 2 || descriptor.SearchCategories[0].ID != "listen" || descriptor.SearchCategories[1].ID != "novel" {
		t.Fatalf("descriptor.SearchCategories = %+v", descriptor.SearchCategories)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	searcher, ok := providerAs[CategorySearcher](p)
	if !ok {
		t.Fatal("search capability does not expose CategorySearcher")
	}
	ctx := context.Background()
	items, _, warning, err := searcher.SearchInCategory(ctx, 1, "斗破", "")
	if err != nil || warning != "" || len(items) != 1 || items[0].Title != "2:all" {
		t.Fatalf("default search = %+v, %q, %v", items, warning, err)
	}
	items, _, warning, err = searcher.SearchInCategory(ctx, 1, "斗破", "novel")
	if err != nil || warning != "cat:novel" || len(items) != 1 || items[0].Title != "3:novel" {
		t.Fatalf("category search = %+v, %q, %v", items, warning, err)
	}

	Register(descriptor, func(Host) Provider { return p })
	t.Cleanup(func() { Unregister(descriptor.ID) })
	if !ValidNativeSearchCategory(descriptor.ID, "") || !ValidNativeSearchCategory(descriptor.ID, "novel") || ValidNativeSearchCategory(descriptor.ID, "drama") {
		t.Fatalf("ValidNativeSearchCategory unexpected results")
	}
	if !ValidNativeCategory(descriptor.ID, "drama") || ValidNativeCategory(descriptor.ID, "novel") {
		t.Fatalf("ValidNativeCategory unexpected results")
	}

	engine := &nativeEngine{
		downloader: &Downloader{providers: map[string]Provider{descriptor.ID: p}},
		covers:     newNativeCoverCache(t.TempDir(), nil),
	}
	foundSource := false
	for _, info := range engine.sourceList() {
		if info.ID == descriptor.ID {
			foundSource = true
			if len(info.SearchCategories) != 2 || info.SearchCategories[0].ID != "listen" || info.SearchCategories[1].ID != "novel" {
				t.Fatalf("sourceList SearchCategories = %+v", info.SearchCategories)
			}
		}
	}
	if !foundSource {
		t.Fatalf("sourceList missing %s", descriptor.ID)
	}
	if res, err := engine.nativeCatalog(ctx, nativeInput{Source: descriptor.ID, Query: "斗破", Category: "novel", Page: 1}); err != nil || len(res.Items) != 1 || res.Items[0].Title != "3:novel" {
		t.Fatalf("nativeCatalog search category = %+v, %v", res, err)
	}
	if _, err := engine.nativeCatalog(ctx, nativeInput{Source: descriptor.ID, Query: "斗破", Category: "drama", Page: 1}); err == nil {
		t.Fatal("nativeCatalog unexpectedly accepted discover-only category during search")
	}
}
