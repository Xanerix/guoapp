package core

import (
	"bytes"
	"crypto/aes"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func BenchmarkCENCApplySeek(b *testing.B) {
	key := []byte("0123456789abcdef")
	block, _ := aes.NewCipher(key)
	const sampleCount = 100000
	samples := make([]cencSample, sampleCount)
	spans := make([]uint32, 0, sampleCount*2)
	var offset int64 = 1024
	for i := range samples {
		samples[i] = cencSample{
			offset:    offset,
			size:      4096,
			iv:        [16]byte{byte(i), byte(i >> 8), 1, 2, 3, 4, 5, 6},
			spanStart: uint32(len(spans)),
			spanLen:   2,
		}
		spans = append(spans, 16, 4080)
		offset += 4096
	}
	layout := &cencLayout{block: block, total: offset, samples: samples, spans: spans}
	chunk := make([]byte, 64*1024)
	seekOffset := samples[sampleCount-100].offset
	b.ResetTimer()
	b.ReportAllocs()
	for range b.N {
		cursor := -1
		layout.applyAt(seekOffset, chunk, &cursor)
	}
}

func BenchmarkCoverCachedPaths(b *testing.B) {
	dir := b.TempDir()
	dl := &Downloader{}
	cache := newNativeCoverCache(dir, dl)
	_ = os.MkdirAll(cache.directory, 0700)
	jpeg := append([]byte{0xff, 0xd8, 0xff, 0xe0}, bytes.Repeat([]byte{0x42}, 1024)...)
	const count = 300
	dramas := make([]LibraryDrama, count)
	for i := range dramas {
		id := "hongguo:" + strconv.Itoa(i)
		cover := "https://example.com/cover/" + strconv.Itoa(i) + ".jpg"
		dramas[i] = LibraryDrama{ID: id, Source: "hongguo", Cover: cover}
		key, _, _, _ := cache.coverKey(dramas[i])
		path := filepath.Join(cache.directory, key+".img")
		_ = os.WriteFile(path, jpeg, 0600)
		now := time.Now()
		cache.entries[key] = nativeCoverEntry{
			size:      int64(len(jpeg)),
			updatedAt: now,
			usedAt:    now,
			heic:      false,
			heicKnown: true,
		}
	}
	cache.scanned = true
	b.ResetTimer()
	b.ReportAllocs()
	for range b.N {
		paths := cache.cachedPaths(dramas)
		if len(paths) != count {
			b.Fatalf("got %d", len(paths))
		}
	}
}

func BenchmarkNativeDecodeCoverXORReject(b *testing.B) {
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x42, 0x19, 0xef}, 60000)...)
	key := byte(0x5a)
	enc := make([]byte, len(png)+1)
	enc[0] = key
	for i, v := range png {
		enc[i+1] = v ^ key
	}
	b.ResetTimer()
	b.ReportAllocs()
	for range b.N {
		out := nativeDecodeCover(enc)
		if len(out) != len(png) {
			b.Fatalf("bad len %d", len(out))
		}
	}
}

func BenchmarkNativeSearchText(b *testing.B) {
	texts := make([]string, 500)
	for i := range texts {
		texts[i] = "废土黑作坊：从造一级弹开始 第" + strconv.Itoa(i) + "季 现代青年徐阳穿越到大楚玄幻奇幻系统升级流 " + strings.Repeat("短剧标签 ", 5)
	}
	b.ResetTimer()
	b.ReportAllocs()
	for range b.N {
		for _, text := range texts {
			_ = NativeSearchText(text)
		}
	}
}
