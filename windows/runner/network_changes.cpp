#include <winsock2.h>
#include <ws2ipdef.h>
#include <iphlpapi.h>

#include "network_changes.h"

#include <flutter/standard_method_codec.h>

#include <array>
#include <cstring>
#include <set>
#include <tuple>

namespace {

using Address = std::array<unsigned char, 16>;

Address AddressBytes(const SOCKADDR_INET& address) {
  Address bytes{};
  if (address.si_family == AF_INET) {
    std::memcpy(bytes.data(), &address.Ipv4.sin_addr, sizeof(IN_ADDR));
  } else {
    std::memcpy(bytes.data(), &address.Ipv6.sin6_addr, sizeof(IN6_ADDR));
  }
  return bytes;
}

}

struct NetworkChanges::State {
  std::set<std::tuple<ADDRESS_FAMILY, ULONG64, ULONG, BOOLEAN>> interfaces;
  std::set<std::tuple<ADDRESS_FAMILY, ULONG64, Address, ULONG>> routes;
  std::set<std::tuple<ADDRESS_FAMILY, ULONG64, Address>> addresses;

  bool operator==(const State&) const = default;
};

std::unique_ptr<NetworkChanges::State> NetworkChanges::ReadState() {
  auto state = std::make_unique<State>();
  PMIB_IPINTERFACE_TABLE interfaces = nullptr;
  if (GetIpInterfaceTable(AF_UNSPEC, &interfaces) != NO_ERROR) return nullptr;
  for (ULONG i = 0; i < interfaces->NumEntries; ++i) {
    const auto& row = interfaces->Table[i];
    if (row.Connected && row.InterfaceLuid.Info.IfType != IF_TYPE_SOFTWARE_LOOPBACK) {
      state->interfaces.emplace(row.Family, row.InterfaceLuid.Value, row.Metric,
                                row.DisableDefaultRoutes);
    }
  }
  FreeMibTable(interfaces);

  PMIB_IPFORWARD_TABLE2 routes = nullptr;
  if (GetIpForwardTable2(AF_UNSPEC, &routes) != NO_ERROR) return nullptr;
  for (ULONG i = 0; i < routes->NumEntries; ++i) {
    const auto& row = routes->Table[i];
    if (row.DestinationPrefix.PrefixLength == 0 && !row.Loopback) {
      state->routes.emplace(row.DestinationPrefix.Prefix.si_family,
                            row.InterfaceLuid.Value, AddressBytes(row.NextHop),
                            row.Metric);
    }
  }
  FreeMibTable(routes);

  PMIB_UNICASTIPADDRESS_TABLE addresses = nullptr;
  if (GetUnicastIpAddressTable(AF_UNSPEC, &addresses) != NO_ERROR) return nullptr;
  for (ULONG i = 0; i < addresses->NumEntries; ++i) {
    const auto& row = addresses->Table[i];
    if (row.DadState == IpDadStatePreferred && !row.SkipAsSource &&
        row.InterfaceLuid.Info.IfType != IF_TYPE_SOFTWARE_LOOPBACK) {
      state->addresses.emplace(row.Address.si_family, row.InterfaceLuid.Value,
                               AddressBytes(row.Address));
    }
  }
  FreeMibTable(addresses);
  return state;
}

NetworkChanges::NetworkChanges(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(messenger, "duanju/network_changes",
               &flutter::StandardMethodCodec::GetInstance()) {
  NotifyRouteChange2(
      AF_UNSPEC,
      [](PVOID context, PMIB_IPFORWARD_ROW2 row, MIB_NOTIFICATION_TYPE) {
        if (row && row->DestinationPrefix.PrefixLength == 0) {
          static_cast<NetworkChanges*>(context)->ScheduleCheck();
        }
      },
      this, FALSE, &route_notification_);
  NotifyIpInterfaceChange(
      AF_UNSPEC,
      [](PVOID context, PMIB_IPINTERFACE_ROW, MIB_NOTIFICATION_TYPE) {
        static_cast<NetworkChanges*>(context)->ScheduleCheck();
      },
      this, FALSE, &interface_notification_);
  NotifyUnicastIpAddressChange(
      AF_UNSPEC,
      [](PVOID context, PMIB_UNICASTIPADDRESS_ROW, MIB_NOTIFICATION_TYPE) {
        static_cast<NetworkChanges*>(context)->ScheduleCheck();
      },
      this, FALSE, &address_notification_);
  state_ = ReadState();
}

NetworkChanges::~NetworkChanges() {
  if (route_notification_) CancelMibChangeNotify2(route_notification_);
  if (interface_notification_) CancelMibChangeNotify2(interface_notification_);
  if (address_notification_) CancelMibChangeNotify2(address_notification_);
}

void NetworkChanges::ScheduleCheck() {
  if (!pending_.exchange(true) && !PostMessageW(window_, kChangeMessage, 0, 0)) {
    pending_ = false;
  }
}

void NetworkChanges::HandleChange() {
  pending_ = false;
  auto current = ReadState();
  if (!current || (state_ && *current == *state_)) return;
  state_ = std::move(current);
  channel_.InvokeMethod("changed", nullptr);
}
