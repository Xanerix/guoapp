package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Config struct {
	dataDir         string
	cacheDir        string
	MaxPagesPerSort int
	PageSize        int
	Retries         int
	InsecureTLS     bool
}

type Downloader struct {
	rankings           rankingCache
	cfg                Config
	client             *http.Client
	reserveMu          sync.Mutex
	reserveNext        uint64
	reservations       map[uint64]reservation
	providerMu         sync.Mutex
	providerHosts      map[string]string
	providersMu        sync.Mutex
	providers          map[string]Provider
	providerRevisions  map[string]uint64
	limiter            *requestLimiter
	proxyRouter        *proxyRouter
	directMu           sync.Mutex
	direct             *http.Client
	diagnostics        *diagnosticLog
	disableHLSAdFilter atomic.Bool
	incognito          atomic.Value
}

func (d *Downloader) filterHLSAdsEnabled() bool {
	return d == nil || !d.disableHLSAdFilter.Load()
}

func DefaultConfig() Config { return Config{MaxPagesPerSort: 50, PageSize: 30, Retries: 2} }

type LibraryDrama struct {
	MetadataSchema int      `json:"metadataSchema"`
	ID             string   `json:"id"`
	Source         string   `json:"source"`
	SourceID       string   `json:"sourceId"`
	Title          string   `json:"title"`
	Description    string   `json:"description"`
	Cover          string   `json:"cover"`
	Episodes       int      `json:"episodes"`
	Category       string   `json:"category"`
	VIP            *bool    `json:"vip"`
	Heat           string   `json:"heat,omitempty"`
	Views          string   `json:"views,omitempty"`
	OnlineDate     string   `json:"onlineDate,omitempty"`
	Score          string   `json:"score,omitempty"`
	Tags           []string `json:"tags,omitempty"`
	ReleaseStatus  string   `json:"releaseStatus,omitempty"`
	Badge          string   `json:"badge,omitempty"`
}

type nativeInput struct {
	started         time.Time
	privacyEpoch    uint64
	Diagnostics     []diagnosticEvent       `json:"diagnostics"`
	Message         string                  `json:"message"`
	Reason          string                  `json:"reason"`
	SystemProxy     nativeSystemProxy       `json:"systemProxy"`
	Settings        nativeResourceSettings  `json:"settings"`
	JobIDs          []string                `json:"jobIds"`
	PlaybackSession string                  `json:"playbackSession"`
	PlaybackScope   string                  `json:"playbackScope"`
	Offline         bool                    `json:"offline"`
	StartMS         int64                   `json:"startMs"`
	DurationMS      int64                   `json:"durationMs"`
	Board           string                  `json:"board"`
	Entries         []nativeDownloadEpisode `json:"entries"`
	JobID           string                  `json:"jobId"`
	Command         string                  `json:"command"`
	Action          string                  `json:"action"`
	Directory       string                  `json:"directory"`
	Cache           string                  `json:"cache"`
	Downloads       string                  `json:"downloads"`
	Source          string                  `json:"source"`
	Page            int                     `json:"page"`
	Query           string                  `json:"query"`
	Category        string                  `json:"category"`
	AllCategories   bool                    `json:"allCategories"`
	Drama           LibraryDrama            `json:"drama"`
	Chapter         Chapter                 `json:"chapter"`
	Index           int                     `json:"index"`
	Quality         int                     `json:"quality"`
	QueueManaged    bool                    `json:"queueManaged,omitempty"`
	Session         string                  `json:"session"`
	Sequence        int64                   `json:"sequence"`
	Force           bool                    `json:"force"`
	Bundled         bool                    `json:"bundled"`
	Version         string                  `json:"version"`
	Since           string                  `json:"since"`
	Account         json.RawMessage         `json:"account"`
	Device          string                  `json:"device"`
	File            string                  `json:"file"`
	URL             string                  `json:"url"`
	Token           string                  `json:"token"`
	Incognito       string                  `json:"incognito"`
	Clear           bool                    `json:"clear"`

	IndexURL          string `json:"indexUrl"`
	Revision          string `json:"revision"`
	AllowSourceChange bool   `json:"allowSourceChange"`
}

type nativeCatalogResult struct {
	Items       []LibraryDrama    `json:"items"`
	HasMore     bool              `json:"hasMore"`
	Page        int               `json:"page"`
	Warning     string            `json:"warning,omitempty"`
	LocalSearch bool              `json:"localSearch"`
	Fresh       bool              `json:"fresh"`
	CoverPaths  map[string]string `json:"coverPaths,omitempty"`
	saveError   error
}

type nativeEnvelope struct {
	OK      bool       `json:"ok"`
	Data    any        `json:"data,omitempty"`
	Error   string     `json:"error,omitempty"`
	Code    string     `json:"code,omitempty"`
	RetryAt *time.Time `json:"retryAt,omitempty"`
}

type nativePlan struct {
	ExpiresAt       int64             `json:"expiresAt,omitempty"`
	PrefetchedBytes int64             `json:"prefetchedBytes,omitempty"`
	DanmakuID       string            `json:"danmakuId,omitempty"`
	DanmakuLocal    bool              `json:"danmakuLocal,omitempty"`
	Local           bool              `json:"local"`
	Offline         bool              `json:"offline"`
	URL             string            `json:"url"`
	DecryptedURL    string            `json:"decryptedUrl,omitempty"`
	Headers         map[string]string `json:"headers"`
	Key             string            `json:"decryptionKey,omitempty"`
	Quality         int               `json:"quality"`
	Qualities       []int             `json:"qualities"`
	Session         string            `json:"session,omitempty"`
	RouteIndex      int               `json:"routeIndex"`
	RouteCount      int               `json:"routeCount"`
}

type nativeSearchEntry struct {
	title string
	desc  string
	tags  []string
	text  string
}

type nativeEngine struct {
	moduleIndexes         moduleIndexCache
	moduleTransport       http.RoundTripper
	modulePreviews        map[string]modulePreview
	settingsMu            sync.Mutex
	settings              nativeResourceSettings
	readMu                sync.Mutex
	reads                 map[string]nativeReadRequest
	readCount             int
	work                  map[string]bool
	downloads             *nativeDownloads
	downloader            *Downloader
	directory             string
	cacheDirectory        string
	videoCache            *videoCache
	defaultDownloads      string
	mu                    sync.Mutex
	installIDMu           sync.Mutex
	catalogs              map[string][]LibraryDrama
	sharedCatalogs        map[string]bool
	catalogIndex          map[string]map[string]int
	catalogStates         map[string]nativeCatalogState
	categoryOptions       map[string][]Category
	categoryVersions      map[string]string
	providerStates        map[string]json.RawMessage
	providerStatesSaved   []byte
	recommendations       map[string]nativeRecommendationState
	incognitoSources      map[string]bool
	catalogSaveError      error
	catalogSaveErrVersion uint64
	catalogDiskVersion    uint64
	catalogWrittenVersion uint64
	catalogWriteMu        sync.Mutex
	catalogFlushMu        sync.Mutex
	catalogFlushToken     uint64
	catalogFlushTimer     *time.Timer
	searchCacheMu         sync.RWMutex
	searchCache           map[string]nativeSearchEntry
	covers                *nativeCoverCache
	stream                *nativeStreamServer
	cast                  nativeCast
	playbacks             map[string]nativePlaybackChoice
	playbackScopes        map[string]*playbackScope
	releasedScopes        []string
	playbackMu            sync.Mutex
	playbackSequence      int64
	playbackCancel        context.CancelFunc
	sourceCatalogMu       sync.Mutex
	sourceCatalogs        map[string]chan struct{}
}

var nativeState struct {
	sync.Mutex
	engine *nativeEngine
}

func NativeText(value any) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case map[string]any:
		for _, key := range []string{"url", "src", "cover", "image", "pic"} {
			if text := NativeText(v[key]); text != "" {
				return text
			}
		}
	case []any:
		for _, entry := range v {
			if text := NativeText(entry); text != "" {
				return text
			}
		}
	case json.Number:
		return string(v)
	case float64:
		return strconv.Itoa(int(v))
	case int:
		return strconv.Itoa(v)
	}
	return ""
}

func NativeNormalize(drama Drama) LibraryDrama {
	cover := ""
	for _, value := range []any{drama.Cover, drama.CoverURL, drama.CoverURLSnake, drama.Image, drama.ImageURL, drama.ImageURLSnake, drama.Img, drama.Pic, drama.Picture, drama.Poster, drama.Thumb, drama.Thumbnail} {
		candidate := NativeText(value)
		if strings.HasPrefix(candidate, "//") {
			candidate = "https:" + candidate
		}
		if IsProviderHTTPMediaURL(candidate) {
			cover = candidate
			break
		}
	}
	episodes := 0
	for _, value := range []any{drama.TotalEpisode, drama.TotalEpisodeSnake, drama.EpisodeCount, drama.EpisodeCountSnake, drama.ChapterCount, drama.ChapterCountSnake, drama.Total, drama.Episodes} {
		if count, _ := strconv.Atoi(NativeText(value)); count > episodes {
			episodes = count
		}
	}
	source, sourceID, _ := SplitProviderDramaID(drama.ID)
	return LibraryDrama{MetadataSchema: 1, ID: drama.ID, Source: source, SourceID: sourceID, Title: drama.DisplayTitle(),
		Description: FirstNonEmpty(drama.Desc, drama.Intro), Cover: cover, Episodes: episodes,
		Category: nativeDramaCategory(drama), VIP: drama.VIP,
		Heat: drama.Heat, Views: drama.Views, OnlineDate: ProviderReleaseDate(drama.OnlineDate), Score: NativeDramaScore(drama.Score),
		Tags: append([]string(nil), drama.Tags...), ReleaseStatus: drama.ReleaseStatus, Badge: drama.Badge}
}

func NativeDramaScore(score string) string {
	score = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(score), "评分"), "分"))
	value, err := strconv.ParseFloat(score, 64)
	if err != nil || !(value > 0 && value <= 10) {
		return ""
	}
	return strconv.FormatFloat(value, 'f', 1, 64)
}

func nativeDramaCategory(drama Drama) string {
	category := FirstNonEmpty(drama.CategoryName, drama.CategoryNameSnake, drama.TypeName, drama.TypeNameSnake, drama.SortName, drama.SortNameSnake, drama.Category)
	if category != "" {
		return category
	}
	switch drama.ChannelName {
	case "真人剧", "短剧", "漫剧", "AI 剧", "AI剧", "AI 短剧", "AI 漫剧", "AI 换脸", "AI 魔改":
		return drama.ChannelName
	}
	return ""
}

func newNativeEngine(directory, cache, downloads string) (*nativeEngine, error) {
	if !filepath.IsAbs(directory) {
		return nil, errors.New("应用数据目录无效")
	}
	if !filepath.IsAbs(cache) {
		return nil, errors.New("应用缓存目录无效")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(cache, 0700); err != nil {
		return nil, err
	}
	moveLegacyNativeCache(directory, cache)
	cfg := DefaultConfig()
	cfg.dataDir = directory
	cfg.cacheDir = cache
	router := &proxyRouter{}
	d := &Downloader{cfg: cfg, providerHosts: map[string]string{}, proxyRouter: router,
		limiter: newRequestLimiter(3, 0), diagnostics: newDiagnosticLog(directory)}
	router.record = d.recordDiagnostic
	transport := newCoreTransport(router.proxy, cfg.InsecureTLS)
	cdn := newCDNTransport(transport, newDNSResolver(transport))
	cdn.record = d.recordDiagnostic
	d.client = &http.Client{Transport: newHuangguoBrowserTransport(cdn, d), Timeout: 45 * time.Second,
		CheckRedirect: func(request *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("站源重定向次数过多")
			}
			if len(via) > 0 && !strings.EqualFold(request.URL.Host, via[0].URL.Host) {
				request.Header.Del("X-Preview-Token")
			}
			return nil
		}}
	engine := &nativeEngine{downloader: d, directory: directory, cacheDirectory: cache, defaultDownloads: nativeDefaultDownloads(directory), catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
	if filepath.IsAbs(downloads) {
		engine.defaultDownloads = filepath.Clean(downloads)
	}
	engine.moduleTransport = newCoreTransport(nil, false)
	d.loadModules()
	engine.videoCache = newVideoCache(cache)
	engine.loadResourceSettings()
	engine.covers = newNativeCoverCache(cache, d)
	var initGroup sync.WaitGroup
	initGroup.Add(3)
	go func() {
		defer initGroup.Done()
		d.loadRankingCache()
	}()
	go func() {
		defer initGroup.Done()
		engine.loadCatalogCache()
	}()
	go func() {
		defer initGroup.Done()
		engine.downloads = newNativeDownloads(engine)
	}()
	initGroup.Wait()
	go engine.covers.scan()
	return engine, nil
}

func NativeRequest(raw string) (result string) {
	input := nativeInput{privacyEpoch: diagnosticEpoch.Load(), started: time.Now()}
	defer func() {
		if recover() != nil {
			result = `{"ok":false,"error":"本地核心处理失败，请重试"}`
			recordNativePanic(input)
		}
	}()
	input.Settings = defaultResourceSettings()
	if len(raw) > 1<<20 || json.Unmarshal([]byte(raw), &input) != nil {
		return `{"ok":false,"error":"请求格式无效"}`
	}
	data, err := nativeDispatch(input)
	envelope := nativeEnvelope{OK: err == nil}
	if err != nil {
		envelope.Error = PublicError(err).Error()
		if errors.Is(err, errUnknownModuleCapability) {
			envelope.Code = "unsupported_module_capability"
		}
		if errors.Is(err, errPlaybackNetwork) {
			envelope.Code = "network_unavailable"
		}
		if errors.Is(err, errNativeLocalFile) {
			envelope.Code = "local_media"
		}
		if errors.Is(err, ErrSourceLogin) {
			envelope.Code = "source_login"
		}
		if errors.Is(err, ErrSourceUnavailable) {
			envelope.Code = "source_unavailable"
		}
		var backoff *RequestBackoff
		if errors.As(err, &backoff) {
			envelope.Code = "source_blocked"
			until := backoff.until
			envelope.RetryAt = &until
		}
	} else {
		envelope.Data = data
	}
	body, marshalErr := json.Marshal(envelope)
	if marshalErr != nil {
		return `{"ok":false,"error":"无法读取站源返回的数据"}`
	}
	return string(body)
}

func nativeRequestEngine(input nativeInput) (*nativeEngine, error) {
	nativeState.Lock()
	defer nativeState.Unlock()
	if input.Action == "initialize" && nativeState.engine == nil {
		engine, err := newNativeEngine(input.Directory, input.Cache, input.Downloads)
		if err != nil {
			return nil, err
		}
		nativeState.engine = engine
	}
	if nativeState.engine == nil {
		return nil, errors.New("应用核心尚未就绪，请重新打开应用")
	}
	return nativeState.engine, nil
}

func nativeDispatch(input nativeInput) (any, error) {
	if input.started.IsZero() {
		input.privacyEpoch = diagnosticEpoch.Load()
		input.started = time.Now()
	}
	if err := nativeAuthorizeInput(input); err != nil {
		return nil, err
	}
	engine, err := nativeRequestEngine(input)
	if err != nil {
		return nil, err
	}
	switch input.Action {
	case "initialize":
		return map[string]any{"version": "0.2.17", "standalone": true, "sources": engine.sourceList()}, nil
	case "recordVideoDiagnostic", "recordDiagnostics", "clearDiagnostics":
		return true, engine.downloader.handleDiagnostics(input)
	}
	if validIncognitoMode(input.Incognito) {
		engine.syncIncognito(input.Incognito, input.Action == "setIncognito" && input.Clear)
	}
	if input.Action == "setIncognito" {
		if !validIncognitoMode(input.Incognito) {
			return nil, errors.New("无痕模式无效")
		}
		return true, nil
	}
	duration := 60 * time.Second
	if input.Action == "moveDownloads" || input.Action == "deleteAllData" {
		duration = 10 * time.Minute
	} else if input.Action == "cacheDownloadDanmaku" {
		duration = 2 * time.Minute
	} else if input.Action == "danmaku" {
		duration = 10 * time.Second
	} else if input.Action == "preload" {
		duration = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), duration)
	defer cancel()
	if input.Action == "danmaku" || input.Action == "preload" || input.Session != "" && (input.Action == "catalog" || input.Action == "categories" || input.Action == "suggestions" || input.Action == "recommendations" || input.Action == "metadata") {
		work, finish, err := engine.beginRead(ctx, input)
		if err != nil {
			return nil, err
		}
		defer finish()
		ctx = work
	}
	switch input.Action {
	case "updateSystemProxy":
		changed, err := engine.updateSystemProxy(input.SystemProxy)
		return map[string]bool{"changed": changed}, err
	case "resetNetwork":
		engine.resetNetwork()
		reason := input.Reason
		if reason != "network_changed" && reason != "resumed" {
			reason = "manual"
		}
		engine.downloader.recordDiagnostic(diagnosticEvent{Event: "network.reset", Level: "info", Message: "reason=" + reason})
		return true, nil
	case "resourceSettings":
		return engine.resourceSettings(), nil
	case "saveResourceSettings":
		return engine.saveResourceSettings(input.Settings)
	case "controlDownloadBatch":
		return engine.downloads.controlBatch(ctx, input.JobIDs, input.Command)
	case "preload":
		return engine.nativePreload(ctx, input)
	case "danmaku":
		return engine.nativeDanmaku(ctx, input)
	case "cancelRead":
		engine.cancelRead(input)
		return true, nil
	case "recommendations":
		return engine.nativeRecommendations(ctx, input)
	case "cachedRecommendations":
		return engine.cachedRecommendations(nativeActionSource(input), input.Category)
	case "modules":
		items, err := engine.modules()
		return map[string]any{"items": items}, err
	case "moduleIndex":
		return engine.moduleStore(ctx, input.IndexURL)
	case "prepareModule":
		return engine.prepareModule(ctx, input.File, input.URL, input.Source, input.Bundled, input.IndexURL, input.Revision)
	case "installModule":
		return engine.installModule(input.Token, input.AllowSourceChange)
	case "uninstallModule":
		return engine.uninstallModule(input.Source)
	case "updateBundledModules":
		return engine.updateBundledModules(ctx)
	case "sourceDevices":
		return engine.sourceDevices(ctx, nativeActionSource(input), input.Command == "register")
	case "soraniAccount", "sourceAccount":
		return engine.sourceAccount(ctx, nativeActionSource(input), input.Command, input.Account)
	case "rankingBoards":
		boards := []RankingBoard{}
		for _, board := range allRankingBoards() {
			if nativeSourceAvailable(board.Source) {
				boards = append(boards, board)
			}
		}
		return map[string]any{"items": boards}, nil
	case "rankings":
		return engine.nativeRanking(ctx, input)
	case "suggestions":
		items, err := engine.suggestions(ctx, nativeActionSource(input), input.Query)
		return map[string]any{"items": items}, err
	case "downloadDirectory":
		engine.downloads.mu.Lock()
		root := engine.downloads.root
		engine.downloads.mu.Unlock()
		return map[string]string{"directory": root}, nil
	case "storage":
		return engine.storage()
	case "installId":
		id, err := engine.installID()
		return map[string]string{"id": id}, err
	case "cache":
		return map[string]int64{"bytes": engine.cacheBytes()}, nil
	case "clearCache":
		return true, engine.clearCache()
	case "deleteAllData":
		leftover, err := engine.deleteAllData()
		return map[string]any{"leftover": leftover}, err
	case "moveDownloads":
		leftover, reason, err := engine.moveDownloads(ctx, input.Directory)
		return map[string]string{"leftover": leftover, "leftoverReason": reason}, err
	case "workLease":
		count, err := engine.workLease(input.JobID, input.Command)
		return map[string]int{"count": count}, err
	case "downloads":
		return engine.downloads.snapshotSince(input.Since)
	case "enqueueDownloads":
		added, err := engine.downloads.enqueueContext(ctx, input)
		return map[string]int{"added": added}, err
	case "controlDownloads":
		return true, engine.downloads.control(input.JobID, input.Command)
	case "beginConversion":
		return engine.downloads.beginConversion(input.JobID)
	case "finishConversion":
		return true, engine.downloads.finishConversion(input.JobID, input.Command, input.DurationMS)
	case "cacheDownloadDanmaku":
		return engine.cacheDownloadDanmaku(ctx, input.JobID, input.DurationMS)
	case "localPlayback":
		plan, _, err := engine.downloads.localPlan(input.Drama.ID, input.Index)
		if err == nil {
			plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
		}
		return plan, err
	case "catalog":
		return engine.nativeCatalog(ctx, input)
	case "cached":
		if !ValidNativeCategory(canonicalProviderSource(input.Source), input.Category) {
			return nil, errors.New("内容分类无效")
		}
		return engine.nativeCached(nativeCatalogKey(input.Source, input.Category), input.AllCategories && input.Category == ""), nil
	case "categories":
		items, err := engine.nativeCategories(ctx, input.Source, input.Force)
		return map[string]any{"items": items}, err
	case "cover":
		return engine.loadCover(ctx, input.Drama, input.Force)
	case "prepareCover":
		return engine.prepareCover(ctx, input.Drama)
	case "detail":
		return engine.nativeDetail(ctx, input.Drama)
	case "seasons":
		return engine.nativeSeasons(ctx, input.Drama)
	case "metadata":
		return engine.nativeMetadata(ctx, input.Drama)
	case "followCheck":
		return engine.nativeFollowCheck(ctx, input.Drama, input.Force)
	case "followSeasons":
		return engine.nativeFollowSeasons(ctx, input.Drama, input.Force)
	case "resolve", "fallback":
		playback, finish, err := engine.nativeBeginPlayback(ctx, input.Sequence)
		if err != nil {
			return nil, err
		}
		defer finish()
		if input.Action == "fallback" {
			return engine.nativeNextPlayback(playback, input.Session)
		}
		return engine.nativeResolve(playback, input)
	case "cancelPlayback":
		engine.nativeCancelPlayback(input.Sequence)
		return true, nil
	case "playbackStatus":
		return map[string]bool{"networkBlocked": engine.playbackNetworkBlocked(input.Session)}, nil
	case "releasePlaybackScope":
		engine.releasePlaybackScope(input.PlaybackScope)
		return true, nil
	case "release":
		engine.nativeReleasePlayback(input.Session)
		return true, nil
	case "cast":
		return engine.nativeCast(ctx, input)
	case "checkUpdate":
		return engine.checkUpdate(ctx, input.Version)
	case "resolveUpdateDownload":
		resolved, err := engine.resolveUpdateDownload(ctx, input.URL)
		if err != nil {
			return nil, err
		}
		return map[string]string{"url": resolved}, nil
	case "reportUsage":
		return true, engine.reportUsage(ctx, input.Version)
	default:
		return nil, errors.New("不支持的应用操作")
	}
}

func (engine *nativeEngine) nativeCatalog(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	source := canonicalProviderSource(input.Source)
	if !registeredProviderSource(source) {
		return nativeCatalogResult{}, errors.New("请选择有效站源")
	}
	category := strings.TrimSpace(input.Category)
	query := strings.TrimSpace(input.Query)
	if query != "" {
		if !ValidNativeSearchCategory(source, category) {
			return nativeCatalogResult{}, errors.New("搜索分类无效")
		}
	} else if !ValidNativeCategory(source, category) {
		return nativeCatalogResult{}, errors.New("内容分类无效")
	}
	cacheKey := nativeCatalogKey(source, category)
	if err := ctx.Err(); err != nil {
		return nativeCatalogResult{}, err
	}
	page := max(1, input.Page)
	if query == "" && !engine.downloader.isIncognito(source) {
		if retried, err := engine.retryCatalogSave(); retried {
			cached := engine.nativeCached(cacheKey, false)
			if err != nil || len(cached.Items) > 0 {
				return cached, nil
			}
		}
	}
	if query == "" && page == 1 && !input.Force {
		if cached := engine.readCatalogCache(cacheKey, false, true); cached.Fresh {
			return cached, nil
		}
	}
	d := engine.downloader
	result := nativeCatalogResult{Items: []LibraryDrama{}, Page: page}
	registered, hasProvider := d.provider(source)
	if searcher, ok := providerAs[CategorySearcher](registered); ok && query != "" {
		items, more, warning, err := searcher.SearchInCategory(ctx, page, query, category)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Warning, result.HasMore = warning, more
		result.CoverPaths = engine.covers.cachedPaths(result.Items)
		return result, nil
	}
	if searcher, ok := providerAs[WarningSearcher](registered); ok && query != "" {
		items, more, warning, err := searcher.SearchWithWarning(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Warning, result.HasMore = warning, more
		result.CoverPaths = engine.covers.cachedPaths(result.Items)
		return result, nil
	}
	if searcher, ok := providerAs[Searcher](registered); ok && query != "" {
		items, more, err := searcher.Search(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.HasMore = more
		result.CoverPaths = engine.covers.cachedPaths(result.Items)
		return result, nil
	}
	if query != "" {
		engine.mu.Lock()
		items := engine.shareCatalogLocked(source)
		engine.mu.Unlock()
		fields := strings.Fields(query)
		words := make([]string, len(fields))
		for index, word := range fields {
			words[index] = NativeSearchText(word)
		}
		for _, item := range items {
			text := engine.dramaSearchText(item)
			matches := true
			for _, word := range words {
				if !strings.Contains(text, word) {
					matches = false
					break
				}
			}
			if matches {
				result.Items = append(result.Items, item)
			}
		}
		result.LocalSearch = true
		result.CoverPaths = engine.covers.cachedPaths(result.Items)
		return result, nil
	}
	unlock, lockErr := engine.lockSourceCatalog(ctx, source)
	if lockErr != nil {
		return nativeCatalogResult{}, lockErr
	}
	defer unlock()
	if err := ctx.Err(); err != nil {
		return result, err
	}
	var items []Drama
	var err error
	if !hasProvider {
		return result, errors.New("请选择有效站源")
	}
	descriptor := registered.Descriptor()
	allowEmptyCatalog := descriptor.AllowEmptyCatalog
	if descriptor.ContinuousFeed {
		engine.mu.Lock()
		known := make(map[string]bool, len(engine.catalogs[cacheKey]))
		for _, drama := range engine.catalogs[cacheKey] {
			known[drama.ID] = true
		}
		engine.mu.Unlock()
		ctx = context.WithValue(ctx, LibraryKnownKey{}, known)
		if page > 1 {
			ctx = context.WithValue(ctx, LibraryMoreKey{}, true)
		}
	}
	items, result.HasMore, err = registered.CatalogPage(ctx, page, category)
	if err != nil && len(items) == 0 {
		return result, err
	}
	if len(items) == 0 && page == 1 && !allowEmptyCatalog {
		return result, errors.New("站源暂未返回剧集，请稍后刷新")
	}
	if err != nil {
		result.Warning = PublicError(err).Error()
	}
	seen := map[string]bool{}
	for _, drama := range items {
		if drama.ID == "" || seen[drama.ID] {
			continue
		}
		seen[drama.ID] = true
		result.Items = append(result.Items, NativeNormalize(drama))
	}
	engine.saveCatalogCache(cacheKey, &result)
	result.CoverPaths = engine.covers.cachedPaths(result.Items)
	return result, nil
}

func (engine *nativeEngine) nativeDetail(ctx context.Context, drama LibraryDrama) (any, error) {
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	raw, chapters, err := p.Detail(ctx, sourceID)
	if err != nil {
		return nil, err
	}
	if len(chapters) == 0 {
		return nil, errors.New("该剧暂时没有可播放的分集")
	}
	if raw.ID == drama.ID {
		drama = MergeNativeDrama(drama, NativeNormalize(raw))
	}
	drama.Source, drama.SourceID, drama.Episodes = source, sourceID, len(chapters)
	if p.Descriptor().KeepDetailEpisodes {
		drama.Episodes = max(drama.Episodes, NativeNormalize(raw).Episodes)
	}
	warning := ""
	if err := engine.saveDetailMetadata(drama); err != nil {
		warning = err.Error()
	}
	return map[string]any{"drama": drama, "chapters": chapters, "warning": warning}, nil
}

func (engine *nativeEngine) nativeResolve(ctx context.Context, input nativeInput) (nativePlan, error) {
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return nativePlan{}, errors.New("剧集信息无效")
	}
	if !input.Force && engine.downloads != nil {
		if plan, found, err := engine.downloads.localPlan(input.Drama.ID, input.Index); found || err != nil {
			if err == nil {
				plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
			}
			return plan, err
		}
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	source, episode := SourceFromDramaID(task.DramaID), videoEpisode(task)
	hongguo := input.PlaybackScope != "" && len(input.PlaybackScope) <= 128 && source == "hongguo" && nativeChapterAvailable(input.Drama, input.Chapter)
	allowReplay := hongguo && !input.Force
	var scope *playbackScope
	var generation, revision uint64
	if hongguo {
		scope = engine.playbackScope(input.PlaybackScope, !allowReplay || !input.Offline)
		if allowReplay && input.Offline {
			return engine.replayPlayback(ctx, scope, input, episode)
		}
		if scope == nil {
			return nativePlan{}, context.Canceled
		}
		revision = playbackSourceRevision()
		if engine.videoCache != nil {
			generation = engine.videoCache.generation()
		}
	}
	media, err := engine.downloader.resolveProviderMedia(ctx, task)
	if scope != nil && (!scope.active() || ctx.Err() != nil) {
		if ctx.Err() != nil {
			return nativePlan{}, ctx.Err()
		}
		return nativePlan{}, context.Canceled
	}
	if err != nil {
		if hongguo && playbackNetworkError(err) {
			if allowReplay {
				return engine.replayPlayback(ctx, scope, input, episode)
			}
			return nativePlan{}, errPlaybackNetwork
		}
		if scope != nil && !errors.Is(err, context.Canceled) {
			quality := input.Quality
			if quality <= 0 || errors.Is(err, ErrSourceLogin) || errors.Is(err, ErrSourceUnavailable) {
				quality = -1
			}
			scope.forget(episode, quality)
		}
		return nativePlan{}, err
	}
	choice := nativePlaybackChoices(media, input.Quality)
	choice.source, choice.episode = source, episode
	choice.scope, choice.generation, choice.revision = scope, generation, revision
	choice.restricted = input.Chapter.VIP || input.Drama.VIP != nil && *input.Drama.VIP
	if p, ok := engine.downloader.provider(choice.source); ok {
		if danmaku, ok := providerAs[DanmakuProvider](p); ok {
			if series, video, valid := danmaku.DanmakuIDs(task); valid {
				choice.danmakuSource, choice.danmakuSeries, choice.danmakuVideo = p.Descriptor().ID, series, video
			}
		}
	}
	return engine.nativeOpenPlayback(ctx, choice)
}
