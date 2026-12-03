package core

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func (engine *nativeEngine) reloadModules(source string) (map[string]any, error) {
	downloader := engine.downloader
	source = strings.TrimSpace(source)
	if source != "" {
		if !filepath.IsLocal(source) || filepath.Base(source) != source || strings.HasPrefix(source, ".") {
			return nil, errors.New("站源无效")
		}
		if _, err := os.Stat(filepath.Join(downloader.moduleRoot(), source)); err != nil {
			return nil, errors.New("该站源不是可重载的模块")
		}
		loadedModules.Lock()
		downloader.reloadModuleLocked(source)
		loadedModules.Unlock()
		if !registeredProviderSource(source) {
			return nil, errors.New("模块重载失败，详见诊断日志")
		}
	} else {
		downloader.loadModules()
	}
	engine.dropModuleCaches(source)
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) dropModuleCaches(source string) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	match := func(key string) bool {
		if source == "" {
			return true
		}
		return key == source || strings.HasPrefix(key, source+"|")
	}
	for key := range engine.catalogs {
		if match(key) {
			delete(engine.catalogs, key)
		}
	}
	for key := range engine.catalogStates {
		if match(key) {
			delete(engine.catalogStates, key)
		}
	}
	for key := range engine.categoryOptions {
		if source == "" || key == source {
			delete(engine.categoryOptions, key)
		}
	}
	for key := range engine.categoryVersions {
		if source == "" || key == source {
			delete(engine.categoryVersions, key)
		}
	}
	_ = engine.writeCatalogDiskLocked()
}
