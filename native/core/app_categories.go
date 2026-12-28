package core

import (
	"context"
	"errors"
	"strings"
)

type CategoryChild struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type Category struct {
	ID       string          `json:"id"`
	Name     string          `json:"name"`
	Children []CategoryChild `json:"children,omitempty"`
}

func nativeCatalogKey(source, category string) string {
	source = canonicalProviderSource(source)
	if category = strings.TrimSpace(category); category != "" {
		return source + "|" + category
	}
	return source
}

func validCategoryID(id string) bool {
	return id != "" && len(id) <= 128 && !strings.ContainsAny(id, "|/\\\x00\r\n")
}

func normalizeCategoryChildren(categories []Category) {
	ids := make(map[string]bool, len(categories))
	for _, parent := range categories {
		ids[parent.ID] = true
	}
	for i, parent := range categories {
		if len(parent.Children) == 0 {
			continue
		}
		children := make([]CategoryChild, 0, len(parent.Children))
		for _, child := range parent.Children {
			child.Name = strings.TrimSpace(child.Name)
			if child.Name == "" || !validCategoryID(child.ID) || strings.TrimSpace(child.ID) != child.ID ||
				ids[child.ID] || strings.HasPrefix(child.ID, "app:") || strings.HasPrefix(child.ID, "local:") {
				continue
			}
			ids[child.ID] = true
			children = append(children, child)
		}
		categories[i].Children = children
	}
}

func ValidNativeCategory(source, category string) bool {
	if category == "" {
		return true
	}
	if !validCategoryID(category) {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false
}

func ValidNativeSearchCategory(source, category string) bool {
	if category == "" {
		return true
	}
	if !validCategoryID(category) {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		for _, item := range descriptor.SearchCategories {
			if item.ID == category {
				return true
			}
		}
	}
	return false
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	source = canonicalProviderSource(source)
	all := []Category{{Name: "全部"}}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	version := providerModuleVersion(p)
	engine.mu.Lock()
	cached := append([]Category{}, engine.categoryOptions[source]...)
	current := engine.categoryVersions[source] == version
	engine.mu.Unlock()
	if len(cached) > 1 && current && !force {
		return cached, nil
	}
	categories, err := p.Categories(ctx, force)
	all = append(all, categories...)
	normalizeCategoryChildren(all)
	if errors.Is(err, ErrCategoriesIncomplete) {
		return all, nil
	}
	if err != nil {
		return nil, err
	}
	if len(all) == 1 {
		return nil, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(source, version, all)
	return all, nil
}

func (engine *nativeEngine) rememberCategories(source, version string, all []Category) {
	engine.mu.Lock()
	if engine.categoryOptions == nil {
		engine.categoryOptions = map[string][]Category{}
	}
	if engine.categoryVersions == nil {
		engine.categoryVersions = map[string]string{}
	}
	engine.categoryOptions[source] = all
	engine.categoryVersions[source] = version
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return
	}
	engine.mu.Unlock()
	engine.scheduleCatalogDiskWrite()
}

func providerModuleVersion(p Provider) string {
	if module, ok := p.(*jsProvider); ok {
		return module.module.manifest.Version
	}
	return ""
}
