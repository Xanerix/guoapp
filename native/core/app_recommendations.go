package core

import (
	"context"
	"encoding/json"
	"errors"
	"time"
)

type nativeRecommendationState struct {
	StateID string          `json:"stateId,omitempty"`
	Query   json.RawMessage `json:"query"`
	Seen    []string        `json:"seen,omitempty"`
	Page    int             `json:"page"`
	HasMore bool            `json:"hasMore"`
}

func recommendationStateID(recommender Recommender) string {
	if js, ok := recommender.(*jsProvider); ok {
		return js.module.origin.StateID
	}
	return ""
}

func (state nativeRecommendationState) matches(recommender Recommender) bool {
	return state.StateID == recommendationStateID(recommender)
}

func nativeRecommendationKey(source, genre string) string {
	return source + "|recommendation:" + genre
}

func (engine *nativeEngine) recommender(source string) (Recommender, error) {
	if engine.downloader != nil {
		if p, ok := engine.downloader.provider(source); ok {
			if recommender, ok := providerAs[Recommender](p); ok {
				return recommender, nil
			}
		}
	}
	return nil, errors.New("请选择有效站源")
}

func (engine *nativeEngine) cachedRecommendationsRaw(source, genre string, withCovers bool) nativeCatalogResult {
	key := nativeRecommendationKey(source, genre)
	engine.mu.Lock()
	items := append([]LibraryDrama{}, engine.catalogs[key]...)
	state, foundState := engine.catalogStates[key]
	saveErr := engine.catalogSaveError
	_, foundRec := engine.recommendations[key]
	engine.mu.Unlock()
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	age := time.Since(state.UpdatedAt)
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !foundState || state.HasMore,
		Fresh:   len(items) > 0 && state.Warning == "" && !state.UpdatedAt.IsZero() && age >= 0 && age < nativeCatalogTTL,
		Warning: state.Warning,
	}
	if saveErr != nil {
		result.Warning = joinNativeWarnings(result.Warning, saveErr.Error())
		result.saveError = saveErr
		result.Fresh, result.HasMore = false, true
	}
	if !foundRec && len(result.Items) > 0 {
		result.Fresh, result.HasMore = false, false
		result.Warning = joinNativeWarnings(result.Warning, "推荐位置已失效，请刷新推荐")
	}
	if withCovers {
		result.CoverPaths = engine.covers.cachedPaths(result.Items)
	}
	return result
}

func (engine *nativeEngine) cachedRecommendations(source, genre string) (nativeCatalogResult, error) {
	recommender, err := engine.recommender(source)
	if err != nil {
		return nativeCatalogResult{}, err
	}
	if err := recommender.ValidRecommendation(genre, nil); err != nil {
		return nativeCatalogResult{}, err
	}
	return engine.cachedRecommendationsRaw(source, genre, true), nil
}

func (engine *nativeEngine) nativeRecommendations(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	source, genre := nativeActionSource(input), input.Category
	recommender, err := engine.recommender(source)
	if err != nil {
		return nativeCatalogResult{}, err
	}
	if err := recommender.ValidRecommendation(genre, nil); err != nil {
		return nativeCatalogResult{}, err
	}
	key := nativeRecommendationKey(source, genre)
	unlock, err := engine.lockSourceCatalog(ctx, source)
	if err != nil {
		return nativeCatalogResult{}, err
	}
	defer unlock()
	if retried, err := engine.retryCatalogSave(); retried {
		cached := engine.cachedRecommendationsRaw(source, genre, true)
		if err != nil || len(cached.Items) > 0 {
			return cached, nil
		}
	}
	cached := engine.cachedRecommendationsRaw(source, genre, false)
	engine.mu.Lock()
	state, found := engine.recommendations[key]
	found = found && state.matches(recommender)
	engine.mu.Unlock()
	if !input.Force && found && len(cached.Items) > 0 && (input.Command != "more" || !state.HasMore) {
		cached.CoverPaths = engine.covers.cachedPaths(cached.Items)
		return cached, nil
	}
	if !input.Force && !found && len(cached.Items) > 0 {
		cached.CoverPaths = engine.covers.cachedPaths(cached.Items)
		return cached, nil
	}
	if input.Force || !found {
		state = nativeRecommendationState{HasMore: true, StateID: recommendationStateID(recommender)}
	}
	page, err := recommender.Recommendations(ctx, genre, state.Query, state.Seen)
	if err != nil {
		if len(cached.Items) == 0 || errors.Is(err, context.Canceled) {
			return nativeCatalogResult{}, err
		}
		cached.Fresh = false
		cached.Warning = joinNativeWarnings(cached.Warning, PublicError(err).Error())
		cached.CoverPaths = engine.covers.cachedPaths(cached.Items)
		return cached, nil
	}
	if err := ctx.Err(); err != nil {
		return nativeCatalogResult{}, err
	}
	engine.mu.Lock()
	if engine.recommendations == nil {
		engine.recommendations = map[string]nativeRecommendationState{}
	}
	previous := engine.catalogs[key]
	if input.Force {
		previous = nil
	}
	seen := make(map[string]bool, len(previous))
	for _, drama := range previous {
		seen[drama.ID] = true
	}
	fresh := make([]LibraryDrama, 0, len(page.Dramas))
	for _, drama := range page.Dramas {
		item := NativeNormalize(drama)
		if old, exists := engine.lookupDramaLocked(source, item.ID); exists {
			item = MergeNativeDrama(old, item)
		}
		if !seen[item.ID] {
			seen[item.ID] = true
			fresh = append(fresh, item)
		}
	}
	if len(fresh) == 0 && page.HasMore {
		engine.mu.Unlock()
		return nativeCatalogResult{}, errors.New("暂时没有新的推荐，已保留上次位置；可重试或刷新推荐")
	}
	items := make([]LibraryDrama, len(previous), len(previous)+len(fresh))
	copy(items, previous)
	items = append(items, fresh...)
	identifiers := make([]string, 0, min(540, len(items)))
	for _, drama := range items[max(0, len(items)-540):] {
		identifiers = append(identifiers, drama.ID)
	}
	state.Query, state.Seen = page.Cursor, identifiers
	state.Page++
	state.HasMore = page.HasMore
	engine.recommendations[key] = state
	engine.replaceCatalogLocked(key, items)
	engine.replaceCatalogLocked(source, mergeNativeCatalog(engine.catalogs[source], fresh))
	engine.commitProviderStateLocked(source)
	engine.catalogStates[key] = nativeCatalogState{UpdatedAt: time.Now(), Page: state.Page, HasMore: state.HasMore}
	result := nativeCatalogResult{Items: engine.shareCatalogLocked(key), Page: state.Page, HasMore: state.HasMore, Fresh: true}
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return result, nil
	}
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.mu.Unlock()
	if err := engine.writeCatalogSnapshot(snapshot); err != nil {
		result.Fresh, result.Warning, result.saveError = false, err.Error(), err
	}
	result.CoverPaths = engine.covers.cachedPaths(result.Items)
	return result, nil
}
