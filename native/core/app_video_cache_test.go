package core

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

const videoDiskKey = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

func openVideoDisk(t *testing.T, root string) (*videoCache, uint64) {
	t.Helper()
	cache := newVideoCache(root)
	t.Cleanup(cache.clear)
	cache.freeSpace = func(string) int64 { return 1 << 30 }
	cache.setLimit(4 << 20)
	return cache, cache.generation()
}

func checkVideoDiskRead(t *testing.T, c *videoCache, gen uint64, v videoVersion, offset int64, want string, next int64) {
	t.Helper()
	data, n := c.read(gen, videoDiskKey, v, offset)
	if string(data) != want || n != next || want == "" && data != nil {
		t.Fatalf("read(%d) = %q, %d; want %q, %d", offset, data, n, want, next)
	}
}

func TestVideoDiskRangesAndRestart(t *testing.T) {
	root := t.TempDir()
	c, g := openVideoDisk(t, root)
	v := videoVersion{ETag: `"v1"`, Total: 1 << 40, ContentType: "video/mp4"}
	buf := []byte("abcd")
	c.store(g, videoDiskKey, v, 2, buf)
	copy(buf, "WXYZ")
	c.store(g, videoDiskKey, v, 10, buf)
	c.store(g, videoDiskKey, v, 4, []byte("cdef"))
	c.store(g, videoDiskKey, v, 5, []byte("de"))
	c.store(g, videoDiskKey, v, 14, []byte("!"))
	c.store(g, videoDiskKey, v, v.Total-1, []byte("z"))
	if n := nativeTreeSize(root); n < 15 || n > 8192 {
		t.Fatalf("unexpected segment storage: %d", n)
	}
	for pass := range 2 {
		if pass == 1 {
			c, g = openVideoDisk(t, root)
		}
		if got, ok := c.lookup(g, videoDiskKey); !ok || got != v {
			t.Fatalf("lookup: %+v, %v", got, ok)
		}
		checkVideoDiskRead(t, c, g, v, 0, "", 2)
		checkVideoDiskRead(t, c, g, v, 3, "bcd", 6)
		checkVideoDiskRead(t, c, g, v, 6, "ef", 8)
		checkVideoDiskRead(t, c, g, v, 8, "", 10)
		checkVideoDiskRead(t, c, g, v, 10, "WXYZ", 14)
		checkVideoDiskRead(t, c, g, v, 15, "", v.Total-1)
		checkVideoDiskRead(t, c, g, v, v.Total-1, "z", v.Total)
		for _, tc := range []struct {
			start, end, first, last int64
			missing                 bool
		}{
			{0, 20, 0, 1, true}, {2, 19, 8, 9, true}, {3, 7, 0, 0, false}, {7, 8, 8, 8, true},
			{9, 9, 9, 9, true}, {10, 14, 0, 0, false}, {10, 16, 15, 16, true}, {v.Total - 1, v.Total - 1, 0, 0, false},
		} {
			first, last, missing := c.gap(g, videoDiskKey, v, tc.start, tc.end)
			if missing != tc.missing || missing && (first != tc.first || last != tc.last) {
				t.Fatalf("gap(%d,%d) = %d,%d,%t; want %+v", tc.start, tc.end, first, last, missing, tc)
			}
		}
	}
}

func TestVideoDiskVersionAndGeneration(t *testing.T) {
	root := t.TempDir()
	c := newVideoCache(root)
	v := videoVersion{ETag: `"v1"`, Total: 10, ContentType: "video/mp4"}
	if c.generation() != 0 {
		t.Fatal("enabled before setLimit")
	}
	c.store(0, videoDiskKey, v, 0, []byte("old"))
	if nativeTreeSize(root) != 0 {
		t.Fatal("disabled cache wrote data")
	}
	c, g := openVideoDisk(t, root)
	c.store(g, videoDiskKey, v, 0, []byte("old"))
	c.invalidate()
	fresh := c.generation()
	if fresh == 0 || fresh == g {
		t.Fatal("generation unchanged")
	}
	c.drop(g, videoDiskKey, v)
	c.store(g, videoDiskKey, v, 3, []byte("bad"))
	if _, ok := c.lookup(g, videoDiskKey); ok {
		t.Fatal("stale generation hit")
	}
	if first, last, missing := c.gap(g, videoDiskKey, v, 1, 4); !missing || first != 1 || last != 4 {
		t.Fatal("stale gap")
	}
	checkVideoDiskRead(t, c, g, v, 0, "", 10)
	v.ContentType = "application/mp4"
	checkVideoDiskRead(t, c, fresh, v, 0, "old", 3)
	checkVideoDiskRead(t, c, fresh, v, 3, "", 10)
	for _, newVersion := range []videoVersion{{ETag: `"v2"`, Total: 10}, {ETag: `"v2"`, Total: 11}} {
		c.store(fresh, videoDiskKey, newVersion, 0, []byte("new"))
		c.drop(fresh, videoDiskKey, v)
		checkVideoDiskRead(t, c, fresh, v, 0, "", v.Total)
		checkVideoDiskRead(t, c, fresh, newVersion, 0, "new", 3)
		v = newVersion
	}
	v.ContentType = "video/mp4"
	c.drop(fresh, videoDiskKey, v)
	if _, ok := c.lookup(fresh, videoDiskKey); ok || nativeTreeSize(root) != 0 {
		t.Fatal("drop retained version")
	}
	c.store(fresh, videoDiskKey, v, 0, []byte("new"))
	c.clear()
	g = c.generation()
	if g == 0 || g == fresh || nativeTreeSize(root) != 0 {
		t.Fatal("clear failed")
	}
	c.store(fresh, videoDiskKey, v, 0, []byte("old"))
	checkVideoDiskRead(t, c, g, v, 0, "", v.Total)
	c.store(g, videoDiskKey, v, 0, []byte("new"))
	checkVideoDiskRead(t, c, g, v, 0, "new", 3)
	c.setLimit(0)
	if c.generation() != 0 || nativeTreeSize(root) != 0 {
		t.Fatal("disable retained data")
	}
	c.setLimit(1 << 20)
	if c.generation() == g {
		t.Fatal("disable reused generation")
	}
}

func TestVideoDiskCorruption(t *testing.T) {
	root := t.TempDir()
	c, g := openVideoDisk(t, root)
	v := videoVersion{ETag: `"media"`, Total: 16}
	for _, offset := range []int64{0, 4, 8, 12} {
		c.store(g, videoDiskKey, v, offset, []byte("abcd"))
	}
	segs := c.index.byKey[videoDiskKey]
	if len(segs) != 4 {
		t.Fatalf("segments: %d", len(segs))
	}
	for i, pos := range []int64{8, segs[1].size - 1} {
		path := segs[i].path
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		b[pos] ^= 1
		if err := os.WriteFile(path, b, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Truncate(segs[2].path, segs[2].size-1); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(c.directory, ".video-aborted"), []byte("partial"), 0600); err != nil {
		t.Fatal(err)
	}
	c, g = openVideoDisk(t, root)
	checkVideoDiskRead(t, c, g, v, 4, "", 12)
	checkVideoDiskRead(t, c, g, v, 0, "", 12)
	checkVideoDiskRead(t, c, g, v, 12, "abcd", 16)
	if got := nativeTreeSize(root); got != segs[3].size {
		t.Fatalf("damaged files left: %d", got)
	}
	if err := os.Remove(segs[3].path); err != nil {
		t.Fatal(err)
	}
	checkVideoDiskRead(t, c, g, v, 12, "", 16)
	if _, ok := c.lookup(g, videoDiskKey); ok {
		t.Fatal("missing segment still indexed")
	}
}

func TestVideoDiskBudgetAndDirectoryLoss(t *testing.T) {
	root := t.TempDir()
	c, g := openVideoDisk(t, root)
	v := videoVersion{ETag: `"v"`, Total: 20}
	for _, offset := range []int64{0, 4, 8} {
		c.store(g, videoDiskKey, v, offset, []byte("data"))
	}
	size := nativeTreeSize(root) / 3
	if size <= 4 {
		t.Fatal("segment overhead not counted")
	}
	old := time.Unix(1000000000, 0)
	for _, s := range c.index.byKey[videoDiskKey] {
		if err := os.Chtimes(s.path, old, old); err != nil {
			t.Fatal(err)
		}
	}
	checkVideoDiskRead(t, c, g, v, 0, "data", 4)
	c.setLimit(size * 2)
	checkVideoDiskRead(t, c, g, v, 4, "", 8)
	if nativeTreeSize(root) != size*2 {
		t.Fatal("limit reduction did not trim")
	}
	c, g = openVideoDisk(t, root)
	c.setLimit(size)
	checkVideoDiskRead(t, c, g, v, 0, "data", 4)
	checkVideoDiskRead(t, c, g, v, 8, "", 20)
	c.freeSpace = func(string) int64 { return videoSpaceReserve }
	c.store(g, videoDiskKey, v, 4, []byte("data"))
	checkVideoDiskRead(t, c, g, v, 0, "data", 4)
	checkVideoDiskRead(t, c, g, v, 4, "", 20)
	c.setLimit(1 << 20)
	if err := os.RemoveAll(c.directory); err != nil {
		t.Fatal(err)
	}
	if first, last, missing := c.gap(g, videoDiskKey, v, 0, 8); !missing || first != 0 || last != 8 {
		t.Fatal("deleted directory retained coverage")
	}
	if err := os.WriteFile(c.directory, []byte("blocked"), 0600); err != nil {
		t.Fatal(err)
	}
	c.freeSpace = nativeFreeSpace
	c.store(g, videoDiskKey, v, 0, []byte("fail"))
	if _, ok := c.lookup(g, videoDiskKey); ok {
		t.Fatal("blocked directory indexed")
	}
	if err := os.Remove(c.directory); err != nil {
		t.Fatal(err)
	}
	c.freeSpace = func(string) int64 { return 1 << 30 }
	c.store(g, videoDiskKey, v, 4, []byte("back"))
	checkVideoDiskRead(t, c, g, v, 4, "back", 8)
}

func TestVideoDiskSegmentCountLimit(t *testing.T) {
	idx := &videoIndex{byKey: make(map[string][]*videoSegment)}
	for i := range videoBaseSegments + 1 {
		s := &videoSegment{videoSegmentHeader: videoSegmentHeader{Key: fmt.Sprintf("%064x", i), Length: 1}, size: 1}
		idx.add(s)
	}
	if removed := idx.trim(10 << 30); len(removed) != 0 {
		t.Fatal("large cache unexpectedly limited to 8192 segments")
	}
	idx.trim(1 << 20)
	if len(idx.byKey) != 8192 || idx.byKey[strings.Repeat("0", 64)] != nil {
		t.Fatal("segment count exceeded or wrong eviction order")
	}
}

func TestVideoDiskConcurrentOverlapAndClear(t *testing.T) {
	root := t.TempDir()
	c, g := openVideoDisk(t, root)
	v := videoVersion{ETag: `"same"`, Total: 128}
	body := bytes.Repeat([]byte("0123456789abcdef"), 8)
	var wg sync.WaitGroup
	for i := range 32 {
		wg.Go(func() {
			offset := (i % 15) * 8
			c.store(g, videoDiskKey, v, int64(offset), body[offset:offset+16])
			if b, n := c.read(g, videoDiskKey, v, int64(offset)); !bytes.Equal(b, body[offset:n]) {
				t.Errorf("bad bytes at %d", offset)
			}
		})
	}
	wg.Wait()
	if _, _, missing := c.gap(g, videoDiskKey, v, 0, 127); missing {
		t.Fatal("overlap lost coverage")
	}
	if c.index.size != nativeTreeSize(root) {
		t.Fatal("disk and index differ")
	}
	for i := range 24 {
		wg.Go(func() {
			c.store(g, videoDiskKey, v, int64(i), body[i:i+16])
			c.read(g, videoDiskKey, v, int64(i))
		})
	}
	c.clear()
	wg.Wait()
	if nativeTreeSize(root) != 0 {
		t.Fatal("stale write survived clear")
	}
}
