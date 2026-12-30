package core

import "strings"

func validIncognitoMode(mode string) bool {
	return mode == "off" || mode == "adult" || mode == "all"
}

func nativeBaseSource(key string) string {
	base, _, _ := strings.Cut(key, "|")
	return canonicalProviderSource(base)
}

func nativeDramaSource(id string) string {
	if source := SourceFromDramaID(id); source != "" {
		return source
	}
	source, _, ok := strings.Cut(strings.TrimSpace(id), ":")
	if !ok {
		return ""
	}
	return canonicalProviderSource(source)
}

func (d *Downloader) incognitoMode() string {
	if d == nil {
		return "off"
	}
	if mode, ok := d.incognito.Load().(string); ok && validIncognitoMode(mode) {
		return mode
	}
	return "off"
}

func (d *Downloader) setIncognitoMode(mode string) string {
	if d == nil || !validIncognitoMode(mode) {
		return "off"
	}
	if d.incognito.Load() == mode {
		return mode
	}
	if log := d.diagnostics; log != nil {
		log.mu.Lock()
		defer log.mu.Unlock()
	}
	previous := d.incognitoMode()
	d.incognito.Store(mode)
	if previous != mode && d.diagnostics != nil {
		d.diagnostics.privacyEpoch = diagnosticEpoch.Add(1)
	}
	return previous
}

func (d *Downloader) isIncognito(source string) bool {
	if d == nil {
		return false
	}
	switch d.incognitoMode() {
	case "all":
		return true
	case "adult":
		base := nativeBaseSource(source)
		if base == "" {
			return false
		}
		if p, ok := d.provider(base); ok {
			return p.Descriptor().Adult
		}
		return false
	default:
		return false
	}
}

func (engine *nativeEngine) markIncognitoSourceLocked(source string) {
	base := nativeBaseSource(source)
	if base == "" {
		return
	}
	if engine.incognitoSources == nil {
		engine.incognitoSources = map[string]bool{}
	}
	engine.incognitoSources[base] = true
}

func (engine *nativeEngine) skipDiskSourceLocked(source string) bool {
	base := nativeBaseSource(source)
	return engine.incognitoSources[base] || engine.downloader.isIncognito(base)
}

func (engine *nativeEngine) syncIncognito(mode string, clear bool) {
	if !validIncognitoMode(mode) {
		return
	}
	previous := engine.downloader.setIncognitoMode(mode)
	if engine.videoCache != nil && (clear || previous != mode) {
		engine.videoCache.invalidate()
	}
	if clear || (previous != "off" && previous != mode) {
		engine.clearIncognitoMemory()
	}
}

func (engine *nativeEngine) clearIncognitoMemory() {
	engine.mu.Lock()
	if len(engine.incognitoSources) > 0 {
		for key := range engine.catalogs {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogs, key)
				delete(engine.catalogIndex, key)
				delete(engine.sharedCatalogs, key)
			}
		}
		for key := range engine.catalogStates {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogStates, key)
			}
		}
		for key := range engine.recommendations {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.recommendations, key)
			}
		}
		for source := range engine.incognitoSources {
			delete(engine.categoryOptions, source)
			delete(engine.categoryVersions, source)
		}
		for key := range engine.providerStates {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.providerStates, key)
			}
		}
		clear(engine.incognitoSources)
	}
	engine.mu.Unlock()
	engine.searchCacheMu.Lock()
	clear(engine.searchCache)
	engine.searchCacheMu.Unlock()
	if engine.covers != nil {
		engine.covers.clearMemory()
	}
	if engine.downloader != nil {
		engine.downloader.clearIncognitoRankings()
	}
}

func (d *Downloader) clearIncognitoRankings() {
	cache := &d.rankings
	cache.mu.Lock()
	defer cache.mu.Unlock()
	for key := range cache.incognito {
		delete(cache.pages, key)
	}
	clear(cache.incognito)
}
