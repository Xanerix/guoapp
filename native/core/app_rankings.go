package core

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

func (d *Downloader) loadRankingCache() {
	cache := &d.rankings
	cache.pages, cache.pending = map[string]RankingPage{}, map[string]*rankingCall{}
	file, err := os.Open(filepath.Join(d.cfg.cacheDir, "rankings.json"))
	if err != nil {
		return
	}
	defer file.Close()
	body, err := io.ReadAll(io.LimitReader(file, (8<<20)+1))
	if err != nil || len(body) > 8<<20 {
		return
	}
	var pages map[string]RankingPage
	if json.Unmarshal(body, &pages) != nil {
		return
	}
	for key, page := range pages {
		board, valid := findRankingBoard(page.BoardID)
		age := time.Since(page.FetchedAt)
		if !valid || !nativeSourceAvailable(board.Source) || page.Page < 1 || page.Page > 500 ||
			key != page.BoardID+":"+strconv.Itoa(page.Page) || age < 0 || age >= 24*time.Hour || len(page.Items) > 100 {
			continue
		}
		valid = true
		for _, item := range page.Items {
			if SourceFromDramaID(item.Drama.ID) != board.Source || item.Rank < 1 {
				valid = false
				break
			}
		}
		if valid && len(cache.pages) < 128 {
			cache.pages[key] = page
		}
	}
}

func (d *Downloader) writeRankingCacheLocked() {
	if d.cfg.cacheDir == "" {
		return
	}
	filtered := make(map[string]RankingPage, len(d.rankings.pages))
	for key, page := range d.rankings.pages {
		if d.rankings.incognito[key] {
			continue
		}
		if board, found := findRankingBoard(page.BoardID); found && d.isIncognito(board.Source) {
			continue
		}
		filtered[key] = page
	}
	body, err := json.Marshal(filtered)
	if err == nil && len(body) <= 8<<20 {
		_ = writeNativeCacheFile(filepath.Join(d.cfg.cacheDir, "rankings.json"), body)
	}
}

func (engine *nativeEngine) nativeRanking(ctx context.Context, input nativeInput) (any, error) {
	board, found := findRankingBoard(input.Board)
	if !found || !nativeSourceAvailable(board.Source) {
		return nil, errNativeBuildSource
	}
	if input.Page < 1 || input.Page > 500 {
		return nil, errors.New("榜单页码无效")
	}
	page, err := engine.downloader.loadRankingPage(ctx, board, input.Page, input.Force)
	if err != nil {
		return nil, err
	}
	type item struct {
		Rank   int          `json:"rank"`
		Drama  LibraryDrama `json:"drama"`
		Metric string       `json:"metric,omitempty"`
	}
	items := make([]item, 0, len(page.Items))
	dramas := make([]LibraryDrama, 0, len(page.Items))
	engine.mu.Lock()
	library := make(map[string]LibraryDrama, len(engine.catalogs[board.Source]))
	for _, drama := range engine.catalogs[board.Source] {
		library[drama.ID] = drama
	}
	engine.mu.Unlock()
	for _, row := range page.Items {
		drama := NativeNormalize(row.Drama)
		if old, found := library[drama.ID]; found {
			drama = MergeNativeDrama(old, drama)
		}
		items = append(items, item{Rank: row.Rank, Drama: drama, Metric: row.Metric})
		dramas = append(dramas, drama)
	}
	response := map[string]any{"boardId": page.BoardID, "page": page.Page, "items": items,
		"hasMore": page.HasMore, "totalPages": page.TotalPages, "updatedText": page.UpdatedText,
		"fetchedAt": page.FetchedAt, "stale": page.Stale, "warning": page.Warning}
	if coverPaths := engine.covers.cachedPaths(dramas); len(coverPaths) > 0 {
		response["coverPaths"] = coverPaths
	}
	return response, nil
}
