package core

import (
	"context"
	"errors"
	"strings"
	"time"
)

func (engine *nativeEngine) nativeNeedsExtraMetadata(drama LibraryDrama) bool {
	if p, ok := engine.downloader.provider(drama.Source); ok {
		enricher, ok := providerAs[MetadataEnricher](p)
		return ok && enricher.NeedsExtraMetadata(drama)
	}
	return false
}

func (engine *nativeEngine) nativeExtraMetadata(ctx context.Context, drama LibraryDrama) (LibraryDrama, error) {
	source, id, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return drama, errors.New("剧集信息无效")
	}
	if !engine.nativeNeedsExtraMetadata(drama) {
		return drama, nil
	}
	ctx, cancel := context.WithTimeout(context.WithValue(ctx, BackgroundCatalogKey{}, true), 15*time.Second)
	defer cancel()
	p, ok := engine.downloader.provider(source)
	if !ok {
		return drama, errors.New("请选择有效站源")
	}
	enricher, ok := providerAs[MetadataEnricher](p)
	if !ok {
		return drama, nil
	}
	return enricher.ExtraMetadata(ctx, drama, id)
}

func (engine *nativeEngine) clearFollowCache(drama LibraryDrama, season bool) {
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return
	}
	jp, ok := p.(*jsProvider)
	if !ok {
		return
	}
	if season {
		_ = jp.storeCache("seasons:"+sourceID, "", 0)
		return
	}
	_ = jp.storeCache("detail:"+sourceID, "", 0)
	if trimmed, ok := strings.CutPrefix(sourceID, "book-"); ok && trimmed != "" {
		_ = jp.storeCache("book:"+trimmed, "", 0)
	}
	if trimmed, ok := strings.CutPrefix(sourceID, "hg-series-v1:"); ok && trimmed != "" {
		_ = jp.storeCache("detail:"+trimmed, "", 0)
	}
}

func (engine *nativeEngine) nativeFollowCheck(ctx context.Context, drama LibraryDrama, force bool) (any, error) {
	if !force {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	} else {
		engine.clearFollowCache(drama, false)
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	result, err := engine.nativeDetail(ctx, drama)
	if err != nil {
		return nil, err
	}
	return map[string]any{"drama": result.(map[string]any)["drama"]}, nil
}

func (engine *nativeEngine) nativeFollowSeasons(ctx context.Context, drama LibraryDrama, force bool) (any, error) {
	if !force {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	} else {
		engine.clearFollowCache(drama, true)
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	return engine.nativeSeasons(ctx, drama)
}

func (engine *nativeEngine) nativeMetadata(ctx context.Context, drama LibraryDrama) (any, error) {
	source, id, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	enricher, ok := providerAs[MetadataEnricher](p)
	if !ok || !enricher.NeedsExtraMetadata(drama) {
		return map[string]any{"drama": drama, "warning": ""}, nil
	}
	workCtx, cancel := context.WithTimeout(context.WithValue(ctx, BackgroundCatalogKey{}, true), 15*time.Second)
	defer cancel()
	fresh, err := enricher.ExtraMetadata(workCtx, drama, id)
	if err != nil {
		return nil, err
	}
	warning := ""
	if err := engine.saveDetailMetadata(fresh); err != nil {
		warning = err.Error()
	}
	return map[string]any{"drama": fresh, "warning": warning}, nil
}
