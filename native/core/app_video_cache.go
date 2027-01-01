package core

import (
	"bytes"
	"container/list"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	videoBaseSegments    = 8192
	videoSegmentMaxBytes = 1 << 20
	videoHeaderMaxBytes  = 4096
	videoSpaceReserve    = 64 << 20
)

type videoVersion struct {
	ETag        string
	FileHash    string `json:",omitempty"`
	Total       int64
	ContentType string
}

func (v videoVersion) sameVersion(other videoVersion) bool {
	return v.ETag == other.ETag && v.FileHash == other.FileHash && v.Total == other.Total
}

func validVideoFileHash(hash string) bool {
	return len(hash) == 32 && strings.Trim(hash, "0123456789abcdef") == "" && hash != "00000000000000000000000000000000"
}

type videoSegmentHeader struct {
	videoVersion
	Key      string
	Offset   int64
	Length   int64
	Checksum uint32
}

func (h videoSegmentHeader) valid() bool {
	if len(h.Key) != 64 || h.Offset < 0 || h.Length < 1 || h.Length > videoSegmentMaxBytes || h.Total <= h.Offset || h.Length > h.Total-h.Offset {
		return false
	}
	for _, c := range h.Key {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	if len(h.ContentType) > 256 || strings.ContainsAny(h.ContentType, "\r\n") || !utf8.ValidString(h.ContentType) {
		return false
	}
	tag := h.ETag
	if h.FileHash != "" {
		return tag == "" && validVideoFileHash(h.FileHash)
	}
	return len(tag) >= 2 && len(tag) <= 256 && tag[0] == '"' && tag[len(tag)-1] == '"' &&
		!strings.ContainsAny(tag[1:len(tag)-1], "\"\r\n\t ") && utf8.ValidString(tag)
}

func readVideoHeader(r io.Reader, size int64) (videoSegmentHeader, bool) {
	var h videoSegmentHeader
	var prefix [8]byte
	if _, err := io.ReadFull(r, prefix[:]); err != nil {
		return h, false
	}
	n := binary.LittleEndian.Uint32(prefix[:4])
	if n > videoHeaderMaxBytes {
		return h, false
	}
	body := make([]byte, n)
	if _, err := io.ReadFull(r, body); err != nil || crc32.ChecksumIEEE(body) != binary.LittleEndian.Uint32(prefix[4:]) || json.Unmarshal(body, &h) != nil {
		return h, false
	}
	return h, h.valid() && size == 8+int64(n)+h.Length
}

type videoSegment struct {
	videoSegmentHeader
	path   string
	size   int64
	used   time.Time
	item   *list.Element
	fileMu sync.RWMutex
}

func (s *videoSegment) end() int64 { return s.Offset + s.Length }

func (s *videoSegment) load() []byte {
	s.fileMu.RLock()
	defer s.fileMu.RUnlock()
	buf, err := readNativeCacheFile(s.path, s.size)
	if err != nil || int64(len(buf)) != s.size {
		return nil
	}
	h, ok := readVideoHeader(bytes.NewReader(buf), s.size)
	data := buf[s.size-s.Length:]
	if !ok || h != s.videoSegmentHeader || crc32.ChecksumIEEE(data) != s.Checksum {
		return nil
	}
	return data
}

func removeVideoSegments(segments []*videoSegment) {
	for _, s := range segments {
		s.fileMu.Lock()
		_ = os.Remove(s.path)
		s.fileMu.Unlock()
	}
}

type videoIndex struct {
	byKey map[string][]*videoSegment
	lru   list.List
	size  int64
}

func (idx *videoIndex) segments(key string, v videoVersion) []*videoSegment {
	segments := idx.byKey[key]
	if len(segments) == 0 || !segments[0].sameVersion(v) {
		return nil
	}
	return segments
}

func (idx *videoIndex) unlink(s *videoSegment) {
	idx.lru.Remove(s.item)
	s.item = nil
	idx.size -= s.size
}

func (idx *videoIndex) drop(key string) []*videoSegment {
	old := idx.byKey[key]
	delete(idx.byKey, key)
	for _, s := range old {
		idx.unlink(s)
	}
	return old
}

func (idx *videoIndex) remove(s *videoSegment) {
	segments := idx.byKey[s.Key]
	if len(segments) == 1 {
		delete(idx.byKey, s.Key)
	} else {
		i := slices.Index(segments, s)
		idx.byKey[s.Key] = slices.Delete(segments, i, i+1)
	}
	idx.unlink(s)
}

func (idx *videoIndex) trim(limit int64) (removed []*videoSegment) {
	maxSegments := max(int64(videoBaseSegments), limit/(videoSegmentMaxBytes/4))
	for idx.size > limit || int64(idx.lru.Len()) > maxSegments {
		s := idx.lru.Front().Value.(*videoSegment)
		idx.remove(s)
		removed = append(removed, s)
	}
	return removed
}

func (idx *videoIndex) add(s *videoSegment) (removed []*videoSegment) {
	segments := idx.byKey[s.Key]
	if len(segments) > 0 && !segments[0].sameVersion(s.videoVersion) {
		removed = idx.drop(s.Key)
		segments = nil
	}
	i := sort.Search(len(segments), func(i int) bool { return segments[i].Offset >= s.Offset })
	if i > 0 && segments[i-1].end() >= s.end() || i < len(segments) && segments[i].Offset == s.Offset && segments[i].end() > s.end() {
		return []*videoSegment{s}
	}
	j := i
	for j < len(segments) && segments[j].end() <= s.end() {
		idx.unlink(segments[j])
		removed = append(removed, segments[j])
		j++
	}
	idx.byKey[s.Key] = slices.Replace(segments, i, j, s)
	s.item = idx.lru.PushBack(s)
	idx.size += s.size
	return removed
}

type videoCache struct {
	directory string
	freeSpace func(string) int64
	control   sync.Mutex
	active    sync.WaitGroup
	mu        sync.Mutex
	gen       uint64
	limit     int64
	dirInfo   os.FileInfo
	index     *videoIndex
}

func newVideoCache(cacheDirectory string) *videoCache {
	return &videoCache{directory: filepath.Join(cacheDirectory, "playback-v1"), freeSpace: nativeFreeSpace, gen: 1}
}

func (c *videoCache) generation() uint64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.limit == 0 {
		return 0
	}
	return c.gen
}

func (c *videoCache) invalidate() {
	c.mu.Lock()
	c.gen++
	c.mu.Unlock()
}

func (c *videoCache) clear() {
	c.control.Lock()
	defer c.control.Unlock()
	c.reset(false)
}

func (c *videoCache) reset(disable bool) {
	c.mu.Lock()
	limit := c.limit
	c.limit = 0
	c.gen++
	c.mu.Unlock()
	c.active.Wait()
	_ = os.RemoveAll(c.directory)
	c.mu.Lock()
	c.index, c.dirInfo = nil, nil
	if !disable {
		c.limit = limit
	}
	c.mu.Unlock()
}

func (c *videoCache) setLimit(bytes int64) {
	c.control.Lock()
	defer c.control.Unlock()
	if bytes <= 0 {
		c.reset(true)
		return
	}
	c.mu.Lock()
	if c.limit == 0 {
		c.mu.Unlock()
		idx, info := c.scan()
		c.mu.Lock()
		c.index, c.dirInfo = idx, info
	}
	c.limit = bytes
	var removed []*videoSegment
	if c.index != nil {
		removed = c.index.trim(bytes)
	}
	c.mu.Unlock()
	removeVideoSegments(removed)
}

func (c *videoCache) scan() (*videoIndex, os.FileInfo) {
	info, err := os.Lstat(c.directory)
	if err != nil || !info.IsDir() {
		return nil, nil
	}
	files, err := os.ReadDir(c.directory)
	if err != nil {
		return nil, nil
	}
	var segments []*videoSegment
	for _, file := range files {
		path := filepath.Join(c.directory, file.Name())
		stat, err := file.Info()
		if err != nil || !stat.Mode().IsRegular() || !strings.HasSuffix(file.Name(), ".seg") {
			_ = os.Remove(path)
			continue
		}
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		h, ok := readVideoHeader(f, stat.Size())
		_ = f.Close()
		if !ok {
			_ = os.Remove(path)
			continue
		}
		segments = append(segments, &videoSegment{videoSegmentHeader: h, path: path, size: stat.Size(), used: stat.ModTime()})
	}
	slices.SortFunc(segments, func(a, b *videoSegment) int { return a.used.Compare(b.used) })
	idx := &videoIndex{byKey: make(map[string][]*videoSegment)}
	for _, s := range segments {
		removeVideoSegments(idx.add(s))
	}
	return idx, info
}

func (c *videoCache) readyLocked(gen uint64, create bool) bool {
	if c.limit == 0 || gen != c.gen {
		return false
	}
	info, err := os.Lstat(c.directory)
	if os.IsNotExist(err) && create {
		c.index, c.dirInfo = nil, nil
		if os.MkdirAll(c.directory, 0700) == nil {
			info, err = os.Lstat(c.directory)
		}
	}
	if err != nil || !info.IsDir() {
		c.index, c.dirInfo = nil, nil
		return false
	}
	if c.dirInfo == nil || !os.SameFile(c.dirInfo, info) {
		c.index = &videoIndex{byKey: make(map[string][]*videoSegment)}
		c.dirInfo = info
	}
	return true
}

func (c *videoCache) lookup(gen uint64, key string) (videoVersion, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.readyLocked(gen, false) || len(c.index.byKey[key]) == 0 {
		return videoVersion{}, false
	}
	return c.index.byKey[key][0].videoVersion, true
}

func (c *videoCache) gap(gen uint64, key string, v videoVersion, start, end int64) (first, last int64, missing bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.readyLocked(gen, false) {
		return start, end, true
	}
	for _, s := range c.index.segments(key, v) {
		if s.Offset > start {
			return start, min(end, s.Offset-1), true
		}
		start = max(start, s.end())
		if start > end {
			return 0, 0, false
		}
	}
	return start, end, start <= end
}

func (c *videoCache) read(gen uint64, key string, v videoVersion, offset int64) (data []byte, next int64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.readyLocked(gen, false) {
		return nil, v.Total
	}
	c.active.Add(1)
	defer c.active.Done()
	for {
		idx := c.index
		segments := idx.segments(key, v)
		i := sort.Search(len(segments), func(i int) bool { return segments[i].end() > offset })
		if i == len(segments) {
			return nil, v.Total
		}
		s := segments[i]
		if s.Offset > offset {
			return nil, s.Offset
		}
		c.mu.Unlock()
		buf := s.load()
		c.mu.Lock()
		if c.limit == 0 || c.gen != gen || c.index != idx {
			return nil, v.Total
		}
		if s.item == nil {
			continue
		}
		if buf == nil {
			idx.remove(s)
			c.mu.Unlock()
			removeVideoSegments([]*videoSegment{s})
			c.mu.Lock()
			if c.limit == 0 || c.gen != gen || c.index != idx {
				return nil, v.Total
			}
			continue
		}
		idx.lru.MoveToBack(s.item)
		now := time.Now()
		if now.Sub(s.used) >= time.Minute {
			s.used = now
			c.mu.Unlock()
			s.fileMu.RLock()
			_ = os.Chtimes(s.path, now, now)
			s.fileMu.RUnlock()
			c.mu.Lock()
			if c.limit == 0 || c.gen != gen || c.index != idx {
				return nil, v.Total
			}
		}
		return buf[offset-s.Offset:], s.end()
	}
}

func (c *videoCache) store(gen uint64, key string, v videoVersion, offset int64, data []byte) (stored bool) {
	h := videoSegmentHeader{videoVersion: v, Key: key, Offset: offset, Length: int64(len(data))}
	if !h.valid() {
		return
	}
	c.mu.Lock()
	if !c.readyLocked(gen, true) || h.Length > c.limit {
		c.mu.Unlock()
		return
	}
	idx := c.index
	c.active.Add(1)
	c.mu.Unlock()
	defer c.active.Done()
	h.Checksum = crc32.ChecksumIEEE(data)
	body, err := json.Marshal(h)
	if err != nil || len(body) > videoHeaderMaxBytes {
		return
	}
	header := binary.LittleEndian.AppendUint32(nil, uint32(len(body)))
	header = binary.LittleEndian.AppendUint32(header, crc32.ChecksumIEEE(body))
	header = append(header, body...)
	size := int64(len(header) + len(data))
	if available := c.freeSpace(c.directory); available >= 0 && available < size+videoSpaceReserve {
		return
	}
	tmp, err := os.CreateTemp(c.directory, ".video-*")
	if err != nil {
		return
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(header); err == nil {
		_, err = tmp.Write(data)
	}
	if closeErr := tmp.Close(); err != nil || closeErr != nil {
		return
	}
	s := &videoSegment{videoSegmentHeader: h, path: filepath.Join(c.directory, rand.Text()+".seg"), size: size}
	c.mu.Lock()
	if !c.readyLocked(gen, false) || c.index != idx || size > c.limit || os.Rename(tmp.Name(), s.path) != nil {
		c.mu.Unlock()
		return
	}
	removed := idx.add(s)
	removed = append(removed, idx.trim(c.limit)...)
	stored = s.item != nil
	c.mu.Unlock()
	removeVideoSegments(removed)
	return stored
}

func (c *videoCache) drop(gen uint64, key string, v videoVersion) {
	c.mu.Lock()
	if !c.readyLocked(gen, false) || len(c.index.segments(key, v)) == 0 {
		c.mu.Unlock()
		return
	}
	removed := c.index.drop(key)
	c.active.Add(1)
	c.mu.Unlock()
	defer c.active.Done()
	removeVideoSegments(removed)
}
