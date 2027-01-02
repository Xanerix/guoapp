package core

import (
	"errors"
	"fmt"
	"net/netip"
	"strings"
)

var fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")

var nonPublicCDNNetworks = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	fakeIPRange, netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"), netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("64:ff9b::/96"), netip.MustParsePrefix("64:ff9b:1::/48"),
	netip.MustParsePrefix("100::/64"), netip.MustParsePrefix("2001::/32"),
	netip.MustParsePrefix("2001:db8::/32"), netip.MustParsePrefix("2002::/16"),
}

func protectedCDNHost(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, domain := range []string{"tuafjz.cn", "zdmhyg.cn", "lkkwip.cn", "bnfuiu.cn"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func validateSystemDNSAddr(address netip.Addr) error {
	if address.Zone() == "" && fakeIPRange.Contains(address.Unmap()) {
		return nil
	}
	return validatePublicAddr(address)
}

func validatePublicAddr(address netip.Addr) error {
	if !address.IsValid() || address.Zone() != "" {
		return errors.New("地址无效")
	}
	address = address.Unmap()
	if !address.IsGlobalUnicast() || address.IsPrivate() {
		return fmt.Errorf("非公网地址：%s", address)
	}
	for _, network := range nonPublicCDNNetworks {
		if network.Contains(address) {
			return fmt.Errorf("保留地址：%s", address)
		}
	}
	return nil
}

func validateCDNAddresses(addresses []string) error {
	if len(addresses) == 0 {
		return errors.New("CDN 没有可用的公网地址")
	}
	for _, value := range addresses {
		address, err := netip.ParseAddr(value)
		if err != nil || address.Zone() != "" {
			return errors.New("CDN 返回无效地址")
		}
		if err := validatePublicAddr(address); err != nil {
			return fmt.Errorf("CDN 返回%w", err)
		}
	}
	return nil
}
