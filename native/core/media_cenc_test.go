package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/binary"
	"encoding/hex"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func cencTestBox(kind string, parts ...[]byte) []byte {
	body := bytes.Join(parts, nil)
	box := binary.BigEndian.AppendUint32(nil, uint32(len(body)+8))
	return append(append(box, kind...), body...)
}

func cencTestWords(values ...uint32) []byte {
	var data []byte
	for _, value := range values {
		data = binary.BigEndian.AppendUint32(data, value)
	}
	return data
}

func cencTestFile(key []byte, spans [][]uint32, chunkOffsets [2]uint32) ([]byte, []byte, int) {
	block, _ := aes.NewCipher(key)
	sizes := []uint32{40, 33, 50}
	auxiliary := cencTestWords(0, 3)
	if spans != nil {
		auxiliary = cencTestWords(2, 3)
	}
	var clear, protected [][]byte
	for index, size := range sizes {
		sample := make([]byte, size)
		for position := range sample {
			sample[position] = byte(index*61 + position*7 + 1)
		}
		vector := []byte{byte(index + 1), 2, 3, 4, 5, 6, 7, 0xff}
		auxiliary = append(auxiliary, vector...)
		layout := []uint32{0, size}
		if spans != nil {
			layout = spans[index]
			auxiliary = binary.BigEndian.AppendUint16(auxiliary, uint16(len(layout)/2))
			for span := 0; span < len(layout); span += 2 {
				auxiliary = binary.BigEndian.AppendUint16(auxiliary, uint16(layout[span]))
				auxiliary = binary.BigEndian.AppendUint32(auxiliary, layout[span+1])
			}
		}
		encrypted := append([]byte{}, sample...)
		stream := cipher.NewCTR(block, append(vector, make([]byte, 8)...))
		position := uint32(0)
		for span := 0; span < len(layout); span += 2 {
			position += layout[span]
			stream.XORKeyStream(encrypted[position:position+layout[span+1]], encrypted[position:position+layout[span+1]])
			position += layout[span+1]
		}
		clear, protected = append(clear, sample), append(protected, encrypted)
	}
	protection := cencTestBox("sinf",
		cencTestBox("frma", []byte("avc1")),
		cencTestBox("schm", cencTestWords(0), []byte("cenc"), cencTestWords(0x10000)),
		cencTestBox("schi", cencTestBox("tenc", []byte{0, 0, 0, 0, 0, 0, 1, 8}, make([]byte, 16))))
	table := cencTestBox("stbl",
		cencTestBox("stsd", cencTestWords(0, 1), cencTestBox("encv", make([]byte, 78), protection)),
		cencTestBox("stsz", cencTestWords(0, 0, 3), cencTestWords(sizes...)),
		cencTestBox("stsc", cencTestWords(0, 2, 1, 2, 1, 2, 1, 1)),
		cencTestBox("stco", cencTestWords(0, 2, chunkOffsets[0], chunkOffsets[1])),
		cencTestBox("senc", auxiliary))
	head := append(cencTestBox("ftyp", []byte("isom")), cencTestBox("moov", cencTestBox("trak", cencTestBox("mdia", cencTestBox("minf", table))))...)
	gap := []byte("gap between chunks")
	plain := bytes.Join([][]byte{clear[0], clear[1], gap, clear[2]}, nil)
	file := append(append([]byte{}, head...), cencTestBox("mdat", protected[0], protected[1], gap, protected[2])...)
	return file, plain, len(head) + 8
}

func TestCENCLayoutDecryptsAnyRange(t *testing.T) {
	key := []byte("0123456789abcdef")
	for name, spans := range map[string][][]uint32{
		"整帧加密":  nil,
		"分段加密":  {{5, 35}, {3, 10, 4, 16}, {0, 50}},
		"含明文分段": {{5, 35}, {}, {0, 50}},
	} {
		_, _, media := cencTestFile(key, spans, [2]uint32{})
		second := uint32(media + 40 + 33 + len("gap between chunks"))
		file, plain, _ := cencTestFile(key, spans, [2]uint32{uint32(media), second})
		moov := append([]byte{}, file[12:media-8]...)
		layout, err := newCENCLayout(moov, 12, int64(len(file)), key)
		if err != nil {
			t.Fatalf("%s：%v", name, err)
		}
		for _, step := range []int{1, 7, 16, 33, len(file)} {
			output := append([]byte{}, file...)
			for offset := 0; offset < len(output); offset += step {
				layout.apply(int64(offset), output[offset:min(len(output), offset+step)])
			}
			if !bytes.Equal(output[media:], plain) {
				t.Fatalf("%s 按 %d 字节分段解密后内容不对", name, step)
			}
			if !bytes.Contains(output[:media], []byte("avc1")) || bytes.Contains(output[:media], []byte("encv")) || bytes.Contains(output[:media], []byte("sinf")) || bytes.Contains(output[:media], []byte("senc")) {
				t.Fatalf("%s 按 %d 字节分段后文件头仍带加密标记", name, step)
			}
			if len(output) != len(file) {
				t.Fatalf("%s 改变了文件长度", name)
			}
		}
	}
}

func TestCENCRequestRange(t *testing.T) {
	for header, expected := range map[string][3]int64{
		"":              {0, 99, 1},
		"bytes=10-19":   {10, 19, 1},
		"bytes=90-":     {90, 99, 1},
		"bytes=90-500":  {90, 99, 1},
		"bytes=-10":     {90, 99, 1},
		"bytes=100-":    {0, 0, 0},
		"bytes=5-1":     {0, 0, 0},
		"bytes=0-1,5-9": {0, 0, 0},
		"items=0-1":     {0, 0, 0},
	} {
		start, end, valid := cencRequestRange(header, 100)
		if valid != (expected[2] == 1) || valid && (start != expected[0] || end != expected[1]) {
			t.Errorf("%q 解析成 %d-%d %v", header, start, end, valid)
		}
	}
}

func TestStreamCENCQueryAndPrefetch(t *testing.T) {
	key := []byte("0123456789abcdef")
	_, _, media := cencTestFile(key, nil, [2]uint32{})
	second := uint32(media + 40 + 33 + len("gap between chunks"))
	file, plain, _ := cencTestFile(key, nil, [2]uint32{uint32(media), second})

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("ETag", `"v1"`)
		http.ServeContent(w, r, "test.mp4", time.Unix(1700000000, 0), bytes.NewReader(file))
	}))
	defer upstream.Close()

	engine := &nativeEngine{downloader: &Downloader{client: upstream.Client()}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	choice := nativePlaybackChoices(ProviderMedia{
		URL:     upstream.URL + "/video.mp4",
		CENCKey: key,
	}, 0)
	plan, err := engine.nativeOpenPlayback(context.Background(), choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	if plan.DecryptedURL != plan.URL+"?decrypt=1" {
		t.Fatalf("unexpected decrypted url: %q", plan.DecryptedURL)
	}

	engine.mu.Lock()
	streamToken := engine.playbacks[plan.Session].streamSession
	engine.mu.Unlock()
	stream.nativePrefetch(context.Background(), streamToken, plan.URL, 0)

	rawResp, err := http.Get(plan.URL)
	if err != nil {
		t.Fatal(err)
	}
	rawBody, _ := io.ReadAll(rawResp.Body)
	rawResp.Body.Close()
	if !bytes.Equal(rawBody, file) {
		t.Fatalf("raw stream should stay encrypted for mpv")
	}

	decResp, err := http.Get(plan.DecryptedURL)
	if err != nil {
		t.Fatal(err)
	}
	decBody, _ := io.ReadAll(decResp.Body)
	decResp.Body.Close()
	if decResp.StatusCode != http.StatusOK {
		t.Fatalf("decrypted status=%d", decResp.StatusCode)
	}
	if !bytes.Equal(decBody[media:], plain) {
		t.Fatalf("decrypted stream payload mismatch")
	}
	if !bytes.Contains(decBody[:media], []byte("avc1")) || bytes.Contains(decBody[:media], []byte("encv")) {
		t.Fatalf("decrypted stream header still encrypted")
	}

	rangeReq, _ := http.NewRequest(http.MethodGet, plan.DecryptedURL, nil)
	rangeReq.Header.Set("Range", "bytes=10-80")
	rangeResp, err := http.DefaultClient.Do(rangeReq)
	if err != nil {
		t.Fatal(err)
	}
	rangeBody, _ := io.ReadAll(rangeResp.Body)
	rangeResp.Body.Close()
	if rangeResp.StatusCode != http.StatusPartialContent || !bytes.Equal(rangeBody, decBody[10:81]) {
		t.Fatalf("decrypted range mismatch status=%d len=%d", rangeResp.StatusCode, len(rangeBody))
	}
}

func TestStreamLocalCENCDecrypt(t *testing.T) {
	key := []byte("0123456789abcdef")
	_, _, media := cencTestFile(key, nil, [2]uint32{})
	second := uint32(media + 40 + 33 + len("gap between chunks"))
	file, plain, _ := cencTestFile(key, nil, [2]uint32{uint32(media), second})

	localPath := filepath.Join(t.TempDir(), "episode.mp4")
	if err := os.WriteFile(localPath, file, 0600); err != nil {
		t.Fatal(err)
	}

	engine := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	plan := engine.attachLocalDecryptedStream(context.Background(), nativePlan{
		Local: true,
		URL:   localPath,
		Key:   hex.EncodeToString(key),
	})
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	if plan.DecryptedURL == "" || plan.Session == "" {
		t.Fatalf("expected decrypted url and session for local cenc")
	}

	resp, err := http.Get(plan.DecryptedURL)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body[media:], plain) {
		t.Fatalf("local decrypted payload mismatch status=%d", resp.StatusCode)
	}
}

func TestCENCKeystreamMatchesStdCTR(t *testing.T) {
	key := []byte("0123456789abcdef")
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	layout := &cencLayout{block: block}
	ivs := []struct {
		name string
		iv   [16]byte
	}{
		{
			name: "iv8",
			iv:   [16]byte{0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88},
		},
		{
			name: "iv16",
			iv:   [16]byte{0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe},
		},
		{
			name: "carry64",
			iv:   [16]byte{0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe},
		},
		{
			name: "wrap128",
			iv:   [16]byte{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe},
		},
	}
	positions := []int{0, 1, 2, 7, 15, 16, 17, 31, 32, 33, 47, 48, 49, 63, 64, 65}
	lengths := []int{0, 1, 2, 7, 15, 16, 17, 31, 32, 33, 48, 63, 64, 65, 257}
	const totalSize = 512
	plain := make([]byte, totalSize)
	for i := range plain {
		plain[i] = byte(i*31 + 17)
	}

	for _, tc := range ivs {
		expected := append([]byte(nil), plain...)
		cipher.NewCTR(block, tc.iv[:]).XORKeyStream(expected, expected)
		sample := &cencSample{iv: tc.iv}

		for _, pos := range positions {
			for _, length := range lengths {
				if pos+length > totalSize {
					continue
				}
				got := append([]byte(nil), plain[pos:pos+length]...)
				layout.keystream(sample, int64(pos), got)
				if !bytes.Equal(got, expected[pos:pos+length]) {
					t.Fatalf("%s pos=%d len=%d mismatch", tc.name, pos, length)
				}
			}
		}

		for _, step := range []int{1, 3, 7, 15, 16, 17, 31, 33, 64} {
			got := append([]byte(nil), plain...)
			for offset := 0; offset < len(got); offset += step {
				end := min(len(got), offset+step)
				layout.keystream(sample, int64(offset), got[offset:end])
			}
			if !bytes.Equal(got, expected) {
				t.Fatalf("%s chunk step=%d mismatch", tc.name, step)
			}
		}
	}
}

func BenchmarkCENCApply(b *testing.B) {
	key := []byte("0123456789abcdef")
	block, err := aes.NewCipher(key)
	if err != nil {
		b.Fatal(err)
	}
	const chunkSize = 64 << 10
	const sampleSize = 4096
	samples := make([]cencSample, 0, chunkSize/sampleSize)
	var spans []uint32
	for offset := int64(0); offset < chunkSize; offset += sampleSize {
		var iv [16]byte
		binary.BigEndian.PutUint64(iv[:8], uint64(offset+1))
		start := uint32(len(spans))
		spans = append(spans, 12, 1012, 8, 1016, 16, 1008, 6, 1018)
		samples = append(samples, cencSample{
			offset:    offset,
			size:      sampleSize,
			iv:        iv,
			spanStart: start,
			spanLen:   8,
		})
	}
	layout := &cencLayout{
		block:   block,
		total:   chunkSize,
		samples: samples,
		spans:   spans,
	}
	buf := make([]byte, chunkSize)
	b.SetBytes(chunkSize)
	b.ReportAllocs()
	b.ResetTimer()
	for b.Loop() {
		layout.apply(0, buf)
	}
}
