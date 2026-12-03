package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
)

var draftModuleSequence atomic.Uint64

func (engine *nativeEngine) moduleProbe(input nativeInput) (any, error) {
	source := strings.TrimSpace(input.Source)
	manifest := strings.TrimSpace(input.Manifest)
	script := input.Script
	var provider Provider
	var draftModule *jsModule
	draft := manifest != "" || script != ""
	if draft {
		p, id, module, cleanup, err := engine.draftProvider(manifest, script)
		if err != nil {
			return nil, err
		}
		provider = p
		draftModule = module
		source = id
		defer cleanup()
	} else {
		if source == "" {
			return nil, errors.New("站源无效")
		}
		p, ok := engine.downloader.provider(source)
		if !ok {
			return nil, errors.New("站源未加载，请先在模块页启用")
		}
		provider = p
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	var payload any
	var probeErr error
	switch strings.TrimSpace(input.Command) {
	case "categories":
		items, err := provider.Categories(ctx, true)
		payload, probeErr = map[string]any{"items": items}, err
	case "catalog":
		if !draft && !ValidNativeCategory(source, strings.TrimSpace(input.Category)) {
			probeErr = errors.New("分类无效")
			break
		}
		page := input.Page
		if page < 1 {
			page = 1
		}
		items, more, err := provider.CatalogPage(ctx, page, input.Category)
		payload, probeErr = map[string]any{"items": items, "hasMore": more, "page": page}, err
	case "search":
		searcher, ok := providerAs[Searcher](provider)
		if !ok {
			probeErr = errors.New("站源不支持搜索")
			break
		}
		page := input.Page
		if page < 1 {
			page = 1
		}
		items, more, err := searcher.Search(ctx, page, input.Query)
		payload, probeErr = map[string]any{"items": items, "hasMore": more, "page": page}, err
	case "detail":
		item := strings.TrimSpace(input.Item)
		if item == "" {
			probeErr = errors.New("需要 item")
			break
		}
		drama, chapters, err := provider.Detail(ctx, item)
		payload, probeErr = map[string]any{"drama": drama, "chapters": chapters}, err
	case "cover":
		item := strings.TrimSpace(input.Item)
		if item == "" {
			probeErr = errors.New("需要 item")
			break
		}
		drama, _, detailErr := provider.Detail(ctx, item)
		if detailErr != nil {
			probeErr = detailErr
			break
		}
		library := NativeNormalize(drama)
		cover := strings.TrimSpace(library.Cover)
		if cover == "" {
			payload = map[string]any{"cover": "", "error": "站源未返回封面"}
			break
		}
		path, err := engine.covers.load(ctx, library, true)
		size := int64(0)
		if info, statErr := os.Stat(path); statErr == nil {
			size = info.Size()
		}
		payload, probeErr = map[string]any{"cover": cover, "path": path, "size": size}, err
	case "playback":
		item := strings.TrimSpace(input.Item)
		episode := strings.TrimSpace(input.Episode)
		if item == "" || episode == "" {
			probeErr = errors.New("需要 item 与 episode")
			break
		}
		chapter := Chapter{ID: ProviderChapterID(source, item, episode), VideoURL: episode}
		if _, chapters, detailErr := provider.Detail(ctx, item); detailErr == nil {
			for _, candidate := range chapters {
				if candidate.ID == episode || candidate.VideoURL == episode {
					chapter = candidate
					break
				}
			}
		}
		media, err := provider.ResolveMedia(ctx, Task{
			DramaID: ProviderDramaID(source, item),
			Chapter: chapter,
		})
		payload, probeErr = map[string]any{
			"url":            media.URL,
			"referer":        media.Referer,
			"playlist":       media.Playlist,
			"quality":        media.Quality,
			"durationMs":     media.Duration.Milliseconds(),
			"hasCredentials": media.Credentials != nil,
		}, err
	case "verify":
		payload = probeVerify(ctx, provider, source, input)
	default:
		probeErr = errors.New("不支持的调试命令")
	}
	if draftModule != nil {
		hosts := draftModule.UsedHosts()
		if result, ok := payload.(map[string]any); ok {
			result["hostsUsed"] = hosts
			result["draft"] = true
			payload = result
		}
	}
	return payload, probeErr
}

func probeVerify(ctx context.Context, provider Provider, source string, input nativeInput) map[string]any {
	result := map[string]any{}
	categories, err := provider.Categories(ctx, true)
	if err != nil {
		result["categories"] = map[string]any{"error": err.Error()}
		return result
	}
	result["categories"] = map[string]any{"count": len(categories), "items": categories}
	category := strings.TrimSpace(input.Category)
	if category == "" && len(categories) > 0 {
		category = categories[0].ID
	}
	items, more, err := provider.CatalogPage(ctx, 1, category)
	if err != nil {
		result["catalog"] = map[string]any{"category": category, "error": err.Error()}
		return result
	}
	result["catalog"] = map[string]any{"category": category, "count": len(items), "hasMore": more, "items": items}
	if len(items) == 0 {
		result["error"] = "列表为空"
		return result
	}
	item := strings.TrimSpace(items[0].SourceID)
	if item == "" {
		item = strings.TrimSpace(items[0].ID)
	}
	drama, chapters, err := provider.Detail(ctx, item)
	if err != nil {
		result["detail"] = map[string]any{"item": item, "error": err.Error()}
		return result
	}
	result["detail"] = map[string]any{"item": item, "drama": drama, "chapters": chapters}
	if len(chapters) == 0 {
		result["error"] = "详情没有分集"
		return result
	}
	chapter := chapters[0]
	for _, candidate := range chapters {
		if strings.TrimSpace(candidate.VideoURL) != "" {
			chapter = candidate
			break
		}
	}
	media, err := provider.ResolveMedia(ctx, Task{
		DramaID: ProviderDramaID(source, item),
		Chapter: chapter,
	})
	if err != nil {
		result["playback"] = map[string]any{"item": item, "chapter": chapter.ID, "error": err.Error()}
		return result
	}
	result["playback"] = map[string]any{
		"item": item, "chapter": chapter.ID, "url": media.URL, "referer": media.Referer,
		"playlist": media.Playlist, "quality": media.Quality, "durationMs": media.Duration.Milliseconds(),
		"hasCredentials": media.Credentials != nil,
	}
	return result
}

func (engine *nativeEngine) draftProvider(manifest, script string) (Provider, string, *jsModule, func(), error) {
	if strings.TrimSpace(script) == "" {
		return nil, "", nil, nil, errors.New("草稿模块缺少 main.js")
	}
	var parsed ModuleManifest
	if manifest != "" {
		if err := json.Unmarshal([]byte(manifest), &parsed); err != nil {
			return nil, "", nil, nil, fmt.Errorf("manifest.json 无法解析：%w", err)
		}
	}
	id := fmt.Sprintf("mcp-draft-%d", draftModuleSequence.Add(1))
	parsed.ID = id
	if strings.TrimSpace(parsed.Name) == "" {
		parsed.Name = "MCP 草稿"
	}
	if strings.TrimSpace(parsed.Runtime) == "" {
		parsed.Runtime = moduleRuntimeJS
	}
	if parsed.API == 0 {
		parsed.API = moduleAPIVersion
	}
	if parsed.Adult == nil {
		adult := false
		parsed.Adult = &adult
	}
	raw, err := json.Marshal(parsed)
	if err != nil {
		return nil, "", nil, nil, err
	}
	module, err := parseModule(raw, []byte(script))
	if err != nil {
		return nil, "", nil, nil, err
	}
	module.draft = true
	module.hostsUsed = map[string]bool{}
	provider := module.provider(engine.downloader)
	cleanup := func() {
		engine.dropDraftState(id)
	}
	return provider, id, module, cleanup, nil
}

func (engine *nativeEngine) dropDraftState(id string) {
	dataDir := engine.downloader.cfg.dataDir
	if dataDir == "" {
		return
	}
	matches, err := filepath.Glob(filepath.Join(dataDir, moduleStatePrefix+id+"-*"))
	if err != nil {
		return
	}
	for _, path := range matches {
		_ = os.Remove(path)
	}
}
