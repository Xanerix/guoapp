package core

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const nativeCatalogTTL = 15 * time.Minute

const nativeProviderStatesFile = "provider-states.json"

type nativeCatalogState struct {
	UpdatedAt time.Time `json:"updatedAt"`
	Page      int       `json:"page"`
	HasMore   bool      `json:"hasMore"`
	Warning   string    `json:"warning,omitempty"`
}

type nativeCatalogDisk struct {
	Version          int                                  `json:"version"`
	Catalogs         map[string][]LibraryDrama            `json:"catalogs"`
	States           map[string]nativeCatalogState        `json:"states"`
	Categories       map[string][]Category                `json:"categories,omitempty"`
	CategoryVersions map[string]string                    `json:"categoryVersions,omitempty"`
	HongguoApp       json.RawMessage                      `json:"hongguoApp,omitempty"`
	ProviderStates   map[string]json.RawMessage           `json:"providerStates,omitempty"`
	Recommendations  map[string]nativeRecommendationState `json:"recommendations,omitempty"`
}

func (engine *nativeEngine) commitProviderStateLocked(source string) {
	source, _, _ = strings.Cut(source, "|")
	p, ok := engine.downloader.provider(source)
	if !ok {
		return
	}
	stateful, ok := providerAs[CatalogStateful](p)
	if !ok {
		return
	}
	if engine.providerStates == nil {
		engine.providerStates = map[string]json.RawMessage{}
	}
	if raw := stateful.CatalogState(); len(raw) > 0 {
		engine.providerStates[providerStateKey(p)] = raw
	} else {
		delete(engine.providerStates, providerStateKey(p))
	}
}

func (engine *nativeEngine) restoreProviderStates(disk nativeCatalogDisk) {
	if engine.downloader == nil {
		return
	}
	states := disk.ProviderStates
	if _, ok := states["hongguo"]; !ok && len(disk.HongguoApp) > 0 {
		if states == nil {
			states = map[string]json.RawMessage{}
		}
		states["hongguo"] = disk.HongguoApp
	}
	if body, err := os.ReadFile(filepath.Join(engine.directory, nativeProviderStatesFile)); err == nil {
		var saved map[string]json.RawMessage
		if json.Unmarshal(body, &saved) == nil {
			states, engine.providerStatesSaved = saved, body
		}
	}
	defer engine.writeProviderStatesLocked()
	for key, raw := range states {
		source, _, _ := strings.Cut(key, "|")
		if p, ok := engine.downloader.provider(source); ok && providerStateKey(p) == key {
			if stateful, ok := providerAs[CatalogStateful](p); ok {
				stateful.RestoreCatalogState(raw)
				engine.commitProviderStateLocked(source)
			}
		}
	}
}

func (engine *nativeEngine) writeProviderStatesLocked() error {
	filtered := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			filtered[source] = raw
		}
	}
	body, err := json.Marshal(filtered)
	if err != nil || len(filtered) == 0 || bytes.Equal(body, engine.providerStatesSaved) {
		return err
	}
	if err = nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), body); err == nil {
		engine.providerStatesSaved = body
	}
	return err
}

func (engine *nativeEngine) loadCatalogCache() {
	var legacyStates nativeCatalogDisk
	defer func() { engine.restoreProviderStates(legacyStates) }()
	body, err := readNativeCacheFile(filepath.Join(engine.cacheDirectory, "catalogs.json"), nativeCatalogMaxBytes)
	if err != nil {
		return
	}
	var disk nativeCatalogDisk
	if json.Unmarshal(body, &disk) == nil && (disk.Version == 2 || disk.Version == 3) {
		if disk.Catalogs != nil {
			engine.catalogs = disk.Catalogs
			trimNativeCatalogs(engine.catalogs)
			for _, items := range engine.catalogs {
				for index := range items {
					items[index] = migrateNativeDrama(items[index])
				}
			}
		}
		if disk.States != nil {
			engine.catalogStates = disk.States
		}
		engine.categoryOptions = disk.Categories
		engine.categoryVersions = disk.CategoryVersions
		engine.recommendations = make(map[string]nativeRecommendationState)
		for key, state := range disk.Recommendations {
			source, genre, current := strings.Cut(key, "|recommendation:")
			if !current {
				source, genre = "hongguo", key
			}
			if recommender, err := engine.recommender(source); err == nil && state.matches(recommender) && state.Page > 0 && recommender.ValidRecommendation(genre, state.Query) == nil {
				engine.recommendations[nativeRecommendationKey(source, genre)] = state
			}
		}
		legacyStates = nativeCatalogDisk{HongguoApp: disk.HongguoApp, ProviderStates: disk.ProviderStates}
		return
	}
	var legacy map[string][]LibraryDrama
	if json.Unmarshal(body, &legacy) == nil && legacy != nil {
		engine.catalogs = legacy
		trimNativeCatalogs(engine.catalogs)
		for _, items := range engine.catalogs {
			for index := range items {
				items[index] = migrateNativeDrama(items[index])
			}
		}
	}
}

func (engine *nativeEngine) dramaSearchText(item LibraryDrama) string {
	engine.searchCacheMu.RLock()
	if cached, ok := engine.searchCache[item.ID]; ok &&
		cached.title == item.Title &&
		cached.desc == item.Description &&
		slices.Equal(cached.tags, item.Tags) {
		engine.searchCacheMu.RUnlock()
		return cached.text
	}
	engine.searchCacheMu.RUnlock()
	var builder strings.Builder
	builder.Grow(len(item.Title) + len(item.Description) + len(item.Tags)*12 + 2)
	builder.WriteString(item.Title)
	builder.WriteByte(' ')
	builder.WriteString(item.Description)
	for _, tag := range item.Tags {
		builder.WriteByte(' ')
		builder.WriteString(tag)
	}
	text := NativeSearchText(builder.String())
	engine.searchCacheMu.Lock()
	if engine.searchCache == nil {
		engine.searchCache = make(map[string]nativeSearchEntry, 256)
	} else if len(engine.searchCache) >= 16384 {
		clear(engine.searchCache)
	}
	engine.searchCache[item.ID] = nativeSearchEntry{
		title: item.Title,
		desc:  item.Description,
		tags:  slices.Clone(item.Tags),
		text:  text,
	}
	engine.searchCacheMu.Unlock()
	return text
}

func (engine *nativeEngine) catalogIndexLocked(key string) map[string]int {
	if engine.catalogIndex == nil {
		engine.catalogIndex = map[string]map[string]int{}
	}
	if idx, ok := engine.catalogIndex[key]; ok {
		return idx
	}
	items := engine.catalogs[key]
	idx := make(map[string]int, len(items))
	for i, item := range items {
		idx[item.ID] = i
	}
	engine.catalogIndex[key] = idx
	return idx
}

func (engine *nativeEngine) lookupDramaLocked(source, id string) (LibraryDrama, bool) {
	items := engine.catalogs[source]
	if len(items) == 0 {
		return LibraryDrama{}, false
	}
	if i, ok := engine.catalogIndexLocked(source)[id]; ok && i < len(items) && items[i].ID == id {
		return items[i], true
	}
	return LibraryDrama{}, false
}

func (engine *nativeEngine) replaceCatalogLocked(key string, items []LibraryDrama) {
	engine.catalogs[key] = items
	delete(engine.catalogIndex, key)
	delete(engine.sharedCatalogs, key)
}

func (engine *nativeEngine) shareCatalogLocked(key string) []LibraryDrama {
	items := engine.catalogs[key]
	if len(items) > 0 {
		if engine.sharedCatalogs == nil {
			engine.sharedCatalogs = make(map[string]bool)
		}
		engine.sharedCatalogs[key] = true
	}
	return items[:len(items):len(items)]
}

func (engine *nativeEngine) writableCatalogLocked(key string) []LibraryDrama {
	if engine.sharedCatalogs[key] {
		engine.catalogs[key] = slices.Clone(engine.catalogs[key])
		delete(engine.sharedCatalogs, key)
	}
	return engine.catalogs[key]
}

func trimNativeCatalogs(catalogs map[string][]LibraryDrama) {
	for key, items := range catalogs {
		if len(items) > nativeCatalogMaxItems {
			catalogs[key] = append([]LibraryDrama(nil), items[:nativeCatalogMaxItems]...)
		}
	}
}

func migrateNativeDrama(drama LibraryDrama) LibraryDrama {
	if drama.MetadataSchema == 0 && drama.Source == "huangdou" && drama.VIP != nil && !*drama.VIP {
		drama.VIP = nil
	}
	drama.MetadataSchema = 1
	return drama
}

func (engine *nativeEngine) nativeCached(source string, allCategories bool) nativeCatalogResult {
	return engine.readCatalogCache(source, allCategories, false)
}

func (engine *nativeEngine) readCatalogCache(source string, allCategories, freshOnly bool) nativeCatalogResult {
	source = canonicalProviderSource(source)
	engine.mu.Lock()
	state, found := engine.catalogStates[source]
	saveErr := engine.catalogSaveError
	age := time.Since(state.UpdatedAt)
	fresh := state.Warning == "" && saveErr == nil && age >= 0 && age < nativeCatalogTTL
	if freshOnly && !fresh {
		engine.mu.Unlock()
		return nativeCatalogResult{}
	}
	items := append([]LibraryDrama{}, engine.catalogs[source]...)
	if allCategories {
		var keys []string
		for key := range engine.catalogs {
			if strings.HasPrefix(key, source+"|") {
				keys = append(keys, key)
			}
		}
		slices.Sort(keys)
		seen := make(map[string]bool, len(items))
		for _, item := range items {
			seen[item.ID] = true
		}
		for _, key := range keys {
			for _, item := range engine.catalogs[key] {
				if !seen[item.ID] {
					items = append(items, item)
					seen[item.ID] = true
				}
			}
		}
	}
	engine.mu.Unlock()
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !found || state.HasMore,
		Fresh:   len(items) > 0 && fresh,
		Warning: state.Warning,
	}
	if saveErr != nil {
		result.Warning = joinNativeWarnings(result.Warning, saveErr.Error())
		result.saveError = saveErr
		result.Fresh, result.HasMore = false, true
	}
	result.CoverPaths = engine.covers.cachedPaths(result.Items)
	return result
}

func mergeNativeCatalog(first, second []LibraryDrama) []LibraryDrama {
	items := make([]LibraryDrama, len(first), len(first)+len(second))
	copy(items, first)
	indices := make(map[string]int, cap(items))
	for index := range items {
		indices[items[index].ID] = index
	}
	for _, item := range second {
		if index, found := indices[item.ID]; found {
			items[index] = MergeNativeDrama(items[index], item)
		} else {
			indices[item.ID] = len(items)
			items = append(items, item)
		}
	}
	return items
}

func refreshNativeCatalog(previous, page []LibraryDrama) []LibraryDrama {
	items := make([]LibraryDrama, len(page), len(page)+len(previous))
	fresh := make(map[string]int, len(page))
	for i := range page {
		items[i] = MergeNativeDrama(LibraryDrama{}, page[i])
		fresh[page[i].ID] = i
	}
	for i := range previous {
		if index, ok := fresh[previous[i].ID]; ok {
			items[index] = MergeNativeDrama(previous[i], page[index])
		} else {
			items = append(items, previous[i])
		}
	}
	return items
}

func MergeNativeDrama(previous, fresh LibraryDrama) LibraryDrama {
	previous, fresh = migrateNativeDrama(previous), migrateNativeDrama(fresh)
	if previous.ID != "" && fresh.ID != previous.ID {
		return fresh
	}
	if fresh.Source == "" {
		fresh.Source = previous.Source
	}
	if fresh.SourceID == "" {
		fresh.SourceID = previous.SourceID
	}
	if fresh.Title == "" || fresh.Title == "短剧" {
		fresh.Title = previous.Title
	}
	if fresh.Description == "" {
		fresh.Description = previous.Description
	}
	if fresh.Cover == "" {
		fresh.Cover = previous.Cover
	}
	if fresh.Category == "" || nativeGenericCategory(fresh.Category) && previous.Category != "" && !nativeGenericCategory(previous.Category) {
		fresh.Category = previous.Category
	}
	if fresh.Episodes == 0 {
		fresh.Episodes = previous.Episodes
	}
	if fresh.VIP == nil {
		fresh.VIP = previous.VIP
	}
	if fresh.Heat == "" {
		fresh.Heat = previous.Heat
	}
	if fresh.Views == "" {
		fresh.Views = previous.Views
	}
	if fresh.OnlineDate == "" {
		fresh.OnlineDate = previous.OnlineDate
	}
	if fresh.Score == "" {
		fresh.Score = previous.Score
	}
	if len(fresh.Tags) == 0 {
		fresh.Tags = previous.Tags
	}
	if fresh.ReleaseStatus == "" || fresh.ReleaseStatus == "unknown" {
		fresh.ReleaseStatus = previous.ReleaseStatus
	}
	if fresh.Badge == "" {
		fresh.Badge = previous.Badge
	}
	return fresh
}

func nativeGenericCategory(category string) bool {
	switch category {
	case "短剧", "真人剧", "漫剧", "AI剧", "AI 剧", "AI短剧", "AI 短剧", "AI漫剧", "AI 漫剧":
		return true
	}
	return false
}

func (engine *nativeEngine) saveCatalogCache(source string, result *nativeCatalogResult) error {
	engine.mu.Lock()
	previous := engine.catalogs[source]
	state := engine.catalogStates[source]
	pageItems := result.Items
	var items []LibraryDrama
	firstPage := result.Page == 1
	if firstPage {
		items = result.Items
		if len(previous) > 0 {
			items = refreshNativeCatalog(previous, pageItems)
			pageItems = items[:len(pageItems)]
			result.Page = max(1, state.Page)
			descriptor, _ := registeredDescriptor(source)
			if !descriptor.ContinuousFeed && state.Page > 1 {
				result.HasMore = state.HasMore
			}
		}
	} else {
		items = mergeNativeCatalog(previous, result.Items)
		if result.Page < state.Page {
			result.Page, result.HasMore = state.Page, state.HasMore
		}
	}
	engine.replaceCatalogLocked(source, items)
	if firstPage {
		result.Items = engine.shareCatalogLocked(source)
	}
	engine.commitProviderStateLocked(source)
	if result.Warning != "" {
		result.Page = max(1, state.Page)
		result.HasMore = true
	}
	state.Page, state.HasMore = result.Page, result.HasMore
	state.Warning = result.Warning
	if result.Warning == "" {
		state.UpdatedAt = time.Now()
		result.Fresh = true
	}
	engine.catalogStates[source] = state
	if base, _, categorized := strings.Cut(source, "|"); categorized {
		engine.replaceCatalogLocked(base, mergeNativeCatalog(engine.catalogs[base], pageItems))
	}
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.mu.Unlock()
	err := engine.writeCatalogSnapshot(snapshot)
	result.saveError = err
	if err != nil {
		result.Warning = joinNativeWarnings(result.Warning, err.Error())
		result.Fresh, result.HasMore = false, true
	}
	return err
}

type nativeCatalogSnapshot struct {
	version        uint64
	disk           nativeCatalogDisk
	providerStates map[string]json.RawMessage
}

func (engine *nativeEngine) snapshotCatalogDiskLocked() nativeCatalogSnapshot {
	engine.catalogDiskVersion++
	for key, items := range engine.catalogs {
		if len(items) > nativeCatalogMaxItems {
			engine.replaceCatalogLocked(key, slices.Clone(items[:nativeCatalogMaxItems]))
		}
	}
	catalogs := make(map[string][]LibraryDrama, len(engine.catalogs))
	for key := range engine.catalogs {
		if !engine.skipDiskSourceLocked(key) {
			catalogs[key] = engine.shareCatalogLocked(key)
		}
	}
	states := make(map[string]nativeCatalogState, len(engine.catalogStates))
	for key, state := range engine.catalogStates {
		if !engine.skipDiskSourceLocked(key) {
			states[key] = state
		}
	}
	categories := make(map[string][]Category, len(engine.categoryOptions))
	for key, items := range engine.categoryOptions {
		if !engine.skipDiskSourceLocked(key) {
			categories[key] = append([]Category(nil), items...)
		}
	}
	categoryVersions := make(map[string]string, len(engine.categoryVersions))
	for key, version := range engine.categoryVersions {
		if !engine.skipDiskSourceLocked(key) {
			categoryVersions[key] = version
		}
	}
	recommendations := make(map[string]nativeRecommendationState, len(engine.recommendations))
	for key, state := range engine.recommendations {
		if !engine.skipDiskSourceLocked(key) {
			recommendations[key] = state
		}
	}
	providerStates := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			providerStates[source] = raw
		}
	}
	return nativeCatalogSnapshot{
		version: engine.catalogDiskVersion,
		disk: nativeCatalogDisk{
			Version:          3,
			Catalogs:         catalogs,
			States:           states,
			Categories:       categories,
			CategoryVersions: categoryVersions,
			Recommendations:  recommendations,
		},
		providerStates: providerStates,
	}
}

func (engine *nativeEngine) writeCatalogSnapshotLocked(snapshot nativeCatalogSnapshot) (bool, error) {
	if snapshot.version <= engine.catalogWrittenVersion {
		return false, nil
	}
	engine.catalogWrittenVersion = snapshot.version
	body, err := json.Marshal(snapshot.disk)
	if err == nil && len(body) > nativeCatalogMaxBytes {
		err = errNativeCatalogLimit
	}
	if err == nil {
		err = writeNativeCacheFile(filepath.Join(engine.cacheDirectory, "catalogs.json"), body)
	}
	if len(snapshot.providerStates) > 0 {
		if stateBody, stateErr := json.Marshal(snapshot.providerStates); stateErr == nil && !bytes.Equal(stateBody, engine.providerStatesSaved) {
			if writeErr := nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), stateBody); writeErr == nil {
				engine.providerStatesSaved = stateBody
			} else if err == nil {
				err = writeErr
			}
		} else if err == nil && stateErr != nil {
			err = stateErr
		}
	}
	return true, err
}

func (engine *nativeEngine) writeCatalogSnapshot(snapshot nativeCatalogSnapshot) error {
	engine.catalogWriteMu.Lock()
	written, err := engine.writeCatalogSnapshotLocked(snapshot)
	engine.catalogWriteMu.Unlock()
	if !written {
		return nil
	}
	saveErr := nativeSaveError("剧库", err)
	engine.mu.Lock()
	if snapshot.version >= engine.catalogSaveErrVersion {
		engine.catalogSaveError = saveErr
		engine.catalogSaveErrVersion = snapshot.version
	}
	engine.mu.Unlock()
	return saveErr
}

func (engine *nativeEngine) scheduleCatalogDiskWrite() {
	engine.catalogFlushMu.Lock()
	defer engine.catalogFlushMu.Unlock()
	engine.catalogFlushToken++
	token := engine.catalogFlushToken
	if engine.catalogFlushTimer != nil {
		engine.catalogFlushTimer.Stop()
	}
	engine.catalogFlushTimer = time.AfterFunc(400*time.Millisecond, func() {
		engine.mu.Lock()
		engine.catalogFlushMu.Lock()
		if engine.catalogFlushToken != token {
			engine.catalogFlushMu.Unlock()
			engine.mu.Unlock()
			return
		}
		engine.catalogFlushTimer = nil
		engine.catalogFlushMu.Unlock()
		snapshot := engine.snapshotCatalogDiskLocked()
		engine.mu.Unlock()
		_ = engine.writeCatalogSnapshot(snapshot)
	})
}

func (engine *nativeEngine) cancelPendingCatalogFlush() {
	engine.catalogFlushMu.Lock()
	engine.catalogFlushToken++
	if engine.catalogFlushTimer != nil {
		engine.catalogFlushTimer.Stop()
		engine.catalogFlushTimer = nil
	}
	engine.catalogFlushMu.Unlock()
}

func (engine *nativeEngine) writeCatalogDiskLocked() error {
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.catalogWriteMu.Lock()
	written, err := engine.writeCatalogSnapshotLocked(snapshot)
	engine.catalogWriteMu.Unlock()
	if !written {
		return nil
	}
	saveErr := nativeSaveError("剧库", err)
	if snapshot.version >= engine.catalogSaveErrVersion {
		engine.catalogSaveError = saveErr
		engine.catalogSaveErrVersion = snapshot.version
	}
	return saveErr
}

func moveLegacyNativeCache(directory, cache string) {
	if filepath.Clean(directory) == filepath.Clean(cache) {
		return
	}
	for _, name := range []string{"catalogs.json", "rankings.json", "covers-v1"} {
		legacy := filepath.Join(directory, name)
		if _, err := os.Lstat(legacy); os.IsNotExist(err) {
			continue
		}
		target := filepath.Join(cache, name)
		if _, err := os.Lstat(target); os.IsNotExist(err) && os.Rename(legacy, target) == nil {
			continue
		}
		_ = os.RemoveAll(legacy)
	}
}

func writeNativeCacheFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	temporary, err := os.CreateTemp(filepath.Dir(path), ".cache-write-*")
	if err != nil {
		return err
	}
	defer os.Remove(temporary.Name())
	_, writeErr := temporary.Write(data)
	closeErr := temporary.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary.Name(), path)
}

func (engine *nativeEngine) saveDetailMetadata(drama LibraryDrama) error {
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	engine.mu.Lock()
	changed := false
	for key, items := range engine.catalogs {
		if source != "" && nativeBaseSource(key) != source {
			continue
		}
		if idx, ok := engine.catalogIndexLocked(key)[drama.ID]; ok && idx < len(items) && items[idx].ID == drama.ID {
			engine.writableCatalogLocked(key)[idx] = MergeNativeDrama(items[idx], drama)
			changed = true
		}
	}
	if !changed {
		engine.mu.Unlock()
		return nil
	}
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	engine.mu.Unlock()
	engine.scheduleCatalogDiskWrite()
	return nil
}
