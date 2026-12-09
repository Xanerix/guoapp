package core

import (
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

func nativeFastSkipRune(r rune) bool {
	switch r {
	case '·', '—', '‘', '’', '“', '”', '…',
		'　', '、', '。', '〈', '〉', '《', '》',
		'「', '」', '『', '』', '【', '】', '〔', '〕',
		'！', '＂', '＃', '％', '＆', '＇', '（', '）',
		'＊', '，', '－', '．', '／', '：', '；', '？',
		'＠', '［', '＼', '］', '＿', '｛', '｝':
		return true
	}
	return false
}

func NativeSearchText(text string) string {
	var builder strings.Builder
	builder.Grow(len(text))
	fast := true
	for _, r := range text {
		if r < 0x80 {
			if r >= 'A' && r <= 'Z' {
				builder.WriteByte(byte(r + ('a' - 'A')))
			} else if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
				builder.WriteByte(byte(r))
			} else if !unicode.IsSpace(r) && !unicode.IsPunct(r) {
				builder.WriteByte(byte(r))
			}
			continue
		}
		if r >= 0x4E00 && r <= 0x9FFF {
			builder.WriteRune(r)
			continue
		}
		if nativeFastSkipRune(r) {
			continue
		}
		fast = false
		break
	}
	if fast {
		if builder.Len() == 0 {
			return strings.ToLower(strings.TrimSpace(text))
		}
		return builder.String()
	}
	normalized := strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) || unicode.IsPunct(r) {
			return -1
		}
		return unicode.ToLower(r)
	}, norm.NFKC.String(text))
	if normalized == "" {
		return strings.ToLower(strings.TrimSpace(text))
	}
	return normalized
}
