package core

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
	"golang.org/x/net/html"
)

var moduleGzipWriterPool = sync.Pool{
	New: func() any { return gzip.NewWriter(io.Discard) },
}

const (
	moduleCacheEntries    = 512
	moduleCacheValueBytes = 1 << 20
	moduleRandomBytes     = 1024
	moduleSleepLimit      = time.Minute
	moduleHTMLBytes       = 8 << 20
	moduleDerivedBytes    = 1024
)

type moduleCacheEntry struct {
	value   string
	expires time.Time
}

type jsReserveRequest struct {
	URL        string `json:"url"`
	Lane       string `json:"lane"`
	Background bool   `json:"background"`
}

type jsCatalogContext struct {
	More       bool `json:"more"`
	Background bool `json:"background"`
}

type jsHTMLNode struct {
	Tag      string            `json:"tag,omitempty"`
	Attrs    map[string]string `json:"attrs,omitempty"`
	Text     string            `json:"text,omitempty"`
	Children []jsHTMLNode      `json:"children,omitempty"`
}

func (p *jsProvider) hostUtilities(instance *jsInstance) map[string]any {
	vm := instance.vm
	bytesOf, bytesValue := instance.bytesOf, instance.bytesValue
	return map[string]any{
		"retries":  func() int { return p.host.Retries() },
		"maxPages": func() int { return p.host.MaxPages() },
		"reserve": func(request jsReserveRequest) uint64 {
			if _, err := p.allowedAddress(request.URL); err != nil {
				instance.fail(err, false)
			}
			ctx := instance.ctx
			if request.Background {
				ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
			}
			ticket, err := p.host.Reserve(ctx, request.URL, request.Lane)
			if err != nil {
				instance.fail(err, false)
			}
			return ticket
		},
		"sleep": func(milliseconds int64) error {
			timer := time.NewTimer(min(max(time.Duration(milliseconds)*time.Millisecond, 0), moduleSleepLimit))
			defer timer.Stop()
			select {
			case <-timer.C:
				return nil
			case <-instance.ctx.Done():
				return instance.ctx.Err()
			}
		},
		"finishMedia": func(media jsMedia) (jsMedia, error) {
			finished, err := p.host.FinishMedia(instance.ctx, media.providerMedia(), p.module.manifest.ID)
			return moduleMedia(finished), err
		},
		"catalogContext": func() jsCatalogContext {
			more, _ := instance.ctx.Value(LibraryMoreKey{}).(bool)
			background, _ := instance.ctx.Value(BackgroundCatalogKey{}).(bool)
			return jsCatalogContext{More: more, Background: background}
		},
		"isKnown": func(id string) bool {
			known, _ := instance.ctx.Value(LibraryKnownKey{}).(map[string]bool)
			return known[id]
		},
		"reportProgress": func(items goja.Value) error {
			var dramas []Drama
			if err := instance.decode(items, &dramas); err != nil {
				return err
			}
			ReportLibraryProgress(instance.ctx, p.module.manifest.ID, dramas, nil, false)
			return nil
		},
		"cacheGet": func(key string) goja.Value {
			if value, found := p.cached(key); found {
				return vm.ToValue(value)
			}
			return goja.Null()
		},
		"cacheSet": func(key string, value goja.Value, ttl int64) error {
			if goja.IsNull(value) || goja.IsUndefined(value) {
				return p.storeCache(key, "", 0)
			}
			text := value.String()
			if len(text) > moduleCacheValueBytes {
				return errors.New("缓存内容过大")
			}
			return p.storeCache(key, text, time.Duration(ttl)*time.Millisecond)
		},
		"preserveIntegers": preserveIntegers,
		"resolveUrl": func(base, ref string) (string, error) {
			baseURL, err := url.Parse(base)
			if err != nil {
				return "", errors.New("地址无效")
			}
			refURL, err := url.Parse(ref)
			if err != nil {
				return "", errors.New("地址无效")
			}
			return baseURL.ResolveReference(refURL).String(), nil
		},
		"parseHtml": func(text string) (goja.Value, error) {
			if len(text) > moduleHTMLBytes {
				return nil, errors.New("网页内容过大")
			}
			document, err := html.Parse(strings.NewReader(text))
			if err != nil {
				return nil, errors.New("网页无法解析")
			}
			return moduleHTMLValue(vm, document), nil
		},
		"utf8Encode": func(text string) goja.Value { return bytesValue([]byte(text)) },
		"utf8Decode": func(data goja.Value) string { return strings.ToValidUTF8(string(instance.bytesView(data)), "�") },
		"hexEncode":  func(data goja.Value) string { return hex.EncodeToString(instance.bytesView(data)) },
		"hexDecode": func(text string) (goja.Value, error) {
			data, err := hex.DecodeString(strings.TrimSpace(text))
			if err != nil {
				return nil, errors.New("十六进制内容无效")
			}
			return bytesValue(data), nil
		},
		"base64Encode": func(data goja.Value) string { return base64.StdEncoding.EncodeToString(instance.bytesView(data)) },
		"base64Decode": func(text string) (goja.Value, error) {
			text = strings.TrimSpace(text)
			data, err := base64.StdEncoding.Strict().DecodeString(text)
			if err != nil {
				data, err = base64.RawStdEncoding.Strict().DecodeString(text)
			}
			if err != nil {
				return nil, errors.New("Base64 内容无效")
			}
			return bytesValue(data), nil
		},
		"md5": func(data goja.Value) goja.Value {
			sum := md5.Sum(instance.bytesView(data))
			return bytesValue(sum[:])
		},
		"sha256": func(data goja.Value) goja.Value {
			sum := sha256.Sum256(instance.bytesView(data))
			return bytesValue(sum[:])
		},
		"sha512": func(data goja.Value) goja.Value {
			sum := sha512.Sum512(instance.bytesView(data))
			return bytesValue(sum[:])
		},
		"randomBytes": func(size int) (goja.Value, error) {
			if size < 0 || size > moduleRandomBytes {
				return nil, errors.New("随机字节数无效")
			}
			data := make([]byte, size)
			if _, err := rand.Read(data); err != nil {
				return nil, err
			}
			return bytesValue(data), nil
		},
		"aesCbcEncrypt": func(key, iv, data goja.Value) (goja.Value, error) {
			block, vector, plain, err := moduleCBC(bytesOf(key), bytesOf(iv), bytesOf(data))
			if err != nil {
				return nil, err
			}
			cipher.NewCBCEncrypter(block, vector).CryptBlocks(plain, plain)
			return bytesValue(plain), nil
		},
		"aesCbcDecrypt": func(key, iv, data goja.Value) (goja.Value, error) {
			block, vector, sealed, err := moduleCBC(bytesOf(key), bytesOf(iv), bytesOf(data))
			if err != nil {
				return nil, err
			}
			cipher.NewCBCDecrypter(block, vector).CryptBlocks(sealed, sealed)
			return bytesValue(sealed), nil
		},
		"gzip": func(data goja.Value) (goja.Value, error) {
			var packed bytes.Buffer
			writer := moduleGzipWriterPool.Get().(*gzip.Writer)
			writer.Reset(&packed)
			_, writeErr := writer.Write(instance.bytesView(data))
			closeErr := writer.Close()
			writer.Reset(io.Discard)
			moduleGzipWriterPool.Put(writer)
			if writeErr != nil {
				return nil, writeErr
			}
			if closeErr != nil {
				return nil, closeErr
			}
			return bytesValue(packed.Bytes()), nil
		},
		"gunzip": func(data goja.Value) (goja.Value, error) {
			reader, err := gzip.NewReader(bytes.NewReader(instance.bytesView(data)))
			if err != nil {
				return nil, errors.New("gzip 内容无效")
			}
			defer reader.Close()
			plain, err := io.ReadAll(io.LimitReader(reader, ProviderMaxBodyBytes+1))
			if err != nil {
				return nil, errors.New("gzip 内容无效")
			}
			if len(plain) > ProviderMaxBodyBytes {
				return nil, errors.New("解压后内容过大")
			}
			return bytesValue(plain), nil
		},
		"aesGcmSeal": func(key, nonce, plain, extra goja.Value) (goja.Value, error) {
			aead, vector, err := moduleGCM(bytesOf(key), bytesOf(nonce))
			if err != nil {
				return nil, err
			}
			return bytesValue(aead.Seal(nil, vector, bytesOf(plain), bytesOf(extra))), nil
		},
		"aesGcmOpen": func(key, nonce, sealed, extra goja.Value) (goja.Value, error) {
			aead, vector, err := moduleGCM(bytesOf(key), bytesOf(nonce))
			if err != nil {
				return nil, err
			}
			plain, err := aead.Open(nil, vector, bytesOf(sealed), bytesOf(extra))
			if err != nil {
				return nil, errors.New("AES-GCM 校验失败")
			}
			return bytesValue(plain), nil
		},
		"ecdhP256KeyPair": func() (*goja.Object, error) {
			private, err := ecdh.P256().GenerateKey(rand.Reader)
			if err != nil {
				return nil, err
			}
			pair := vm.NewObject()
			_ = pair.Set("privateKey", bytesValue(private.Bytes()))
			_ = pair.Set("publicKey", bytesValue(private.PublicKey().Bytes()))
			return pair, nil
		},
		"ecdhP256": func(privateKey, publicKey goja.Value) (goja.Value, error) {
			private, err := ecdh.P256().NewPrivateKey(bytesOf(privateKey))
			if err != nil {
				return nil, errors.New("ECDH 私钥无效")
			}
			public, err := ecdh.P256().NewPublicKey(bytesOf(publicKey))
			if err != nil {
				return nil, errors.New("ECDH 公钥无效")
			}
			secret, err := private.ECDH(public)
			if err != nil {
				return nil, errors.New("ECDH 协商失败")
			}
			return bytesValue(secret), nil
		},
		"hkdfSha256": func(secret, salt, info goja.Value, length int) (goja.Value, error) {
			if length < 1 || length > moduleDerivedBytes {
				return nil, errors.New("HKDF 长度无效")
			}
			key, err := hkdf.Key(sha256.New, bytesOf(secret), bytesOf(salt), string(bytesOf(info)), length)
			if err != nil {
				return nil, err
			}
			return bytesValue(key), nil
		},
	}
}

func moduleCBC(key, iv, data []byte) (cipher.Block, []byte, []byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, nil, nil, errors.New("AES 密钥长度无效")
	}
	if len(iv) != aes.BlockSize || len(data)%aes.BlockSize != 0 {
		return nil, nil, nil, errors.New("AES 向量或数据长度无效")
	}
	return block, iv, data, nil
}

func moduleGCM(key, nonce []byte) (cipher.AEAD, []byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, nil, errors.New("AES 密钥长度无效")
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, nil, err
	}
	if len(nonce) != aead.NonceSize() {
		return nil, nil, errors.New("AES-GCM 随机数长度无效")
	}
	return aead, nonce, nil
}

func (instance *jsInstance) bytesView(value goja.Value) []byte {
	if text, ok := value.Export().(string); ok {
		return []byte(text)
	}
	var data []byte
	if err := instance.vm.ExportTo(value, &data); err != nil {
		panic(instance.vm.NewTypeError("需要字符串或字节数组"))
	}
	return data
}

func (instance *jsInstance) bytesOf(value goja.Value) []byte {
	if text, ok := value.Export().(string); ok {
		return []byte(text)
	}
	var data []byte
	if err := instance.vm.ExportTo(value, &data); err != nil {
		panic(instance.vm.NewTypeError("需要字符串或字节数组"))
	}
	return append([]byte(nil), data...)
}

func (instance *jsInstance) bytesValue(data []byte) goja.Value {
	array, err := instance.vm.New(instance.vm.Get("Uint8Array"), instance.vm.ToValue(instance.vm.NewArrayBuffer(data)))
	if err != nil {
		panic(err)
	}
	return array
}

func (instance *jsInstance) jsonValue(value any) (goja.Value, error) {
	encoded, err := json.Marshal(value)
	if err != nil {
		return nil, err
	}
	parse, _ := goja.AssertFunction(instance.vm.Get("JSON").ToObject(instance.vm).Get("parse"))
	return parse(goja.Undefined(), instance.vm.ToValue(string(encoded)))
}

func (instance *jsInstance) decode(value goja.Value, target any) error {
	stringify, _ := goja.AssertFunction(instance.vm.Get("JSON").ToObject(instance.vm).Get("stringify"))
	encoded, err := stringify(goja.Undefined(), value)
	if err != nil {
		return err
	}
	return json.Unmarshal([]byte(encoded.String()), target)
}

func (p *jsProvider) cached(key string) (string, bool) {
	p.cacheMu.Lock()
	defer p.cacheMu.Unlock()
	entry, found := p.cache[key]
	if found && !entry.expires.IsZero() && !time.Now().Before(entry.expires) {
		delete(p.cache, key)
		return "", false
	}
	return entry.value, found
}

func (p *jsProvider) storeCache(key, value string, ttl time.Duration) error {
	p.cacheMu.Lock()
	defer p.cacheMu.Unlock()
	if value == "" {
		delete(p.cache, key)
		return nil
	}
	if _, found := p.cache[key]; !found && len(p.cache) >= moduleCacheEntries {
		now := time.Now()
		for name, entry := range p.cache {
			if !entry.expires.IsZero() && !now.Before(entry.expires) {
				delete(p.cache, name)
			}
		}
		for name, entry := range p.cache {
			if len(p.cache) < moduleCacheEntries {
				break
			}
			if !entry.expires.IsZero() {
				delete(p.cache, name)
			}
		}
		if len(p.cache) >= moduleCacheEntries {
			return errors.New("不过期的缓存项过多")
		}
	}
	entry := moduleCacheEntry{value: value}
	if ttl > 0 {
		entry.expires = time.Now().Add(ttl)
	}
	p.cache[key] = entry
	return nil
}

func preserveIntegers(text string) string {
	var out strings.Builder
	out.Grow(len(text) + 64)
	inString, escaped := false, false
	chunkStart := 0
	for index := 0; index < len(text); {
		char := text[index]
		switch {
		case inString:
			if escaped {
				escaped = false
			} else if char == '\\' {
				escaped = true
			} else if char == '"' {
				inString = false
			}
			index++
		case char == '"':
			inString = true
			index++
		case char == '-' || (char >= '0' && char <= '9'):
			end := index + 1
			hasFloat := false
			for end < len(text) {
				b := text[end]
				if b >= '0' && b <= '9' {
					end++
					continue
				}
				if b == '.' || b == 'e' || b == 'E' || b == '+' || b == '-' {
					if b != '-' {
						hasFloat = true
					}
					end++
					continue
				}
				break
			}
			token := text[index:end]
			digits := len(token)
			if token[0] == '-' {
				digits--
			}
			needQuote := false
			if !hasFloat && digits >= 16 {
				if value, err := strconv.ParseInt(token, 10, 64); err != nil || value > 1<<53-1 || value < -(1<<53-1) {
					needQuote = true
				}
			}
			if needQuote {
				out.WriteString(text[chunkStart:index])
				out.WriteByte('"')
				out.WriteString(token)
				out.WriteByte('"')
				chunkStart = end
			}
			index = end
		default:
			index++
		}
	}
	if chunkStart == 0 {
		return text
	}
	out.WriteString(text[chunkStart:])
	return out.String()
}

func moduleHTMLValue(vm *goja.Runtime, node *html.Node) *goja.Object {
	obj := vm.NewObject()
	switch node.Type {
	case html.TextNode:
		if node.Data != "" {
			_ = obj.Set("text", node.Data)
		}
		return obj
	case html.ElementNode:
		if node.Data != "" {
			_ = obj.Set("tag", node.Data)
		}
		if len(node.Attr) > 0 {
			attrs := vm.NewObject()
			for _, attribute := range node.Attr {
				_ = attrs.Set(attribute.Key, attribute.Val)
			}
			_ = obj.Set("attrs", attrs)
		}
	}
	var children []any
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		if child.Type == html.TextNode || child.Type == html.ElementNode {
			children = append(children, moduleHTMLValue(vm, child))
		}
	}
	if len(children) > 0 {
		_ = obj.Set("children", vm.NewArray(children...))
	}
	return obj
}
