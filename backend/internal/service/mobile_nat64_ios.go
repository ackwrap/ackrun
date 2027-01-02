package service

/*
#include <netdb.h>
#include <netinet/in.h>
#include <string.h>
#include <stdlib.h>

// Let Darwin use the current network's DNS64/NAT64 configuration.
static int ackwrap_synthesize(const char *literal, unsigned char *output) {
	struct addrinfo hints = {0}, *result = NULL;
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	hints.ai_flags = AI_DEFAULT;
	if (getaddrinfo(literal, NULL, &hints, &result) != 0) return 0;
	int found = 0;
	for (struct addrinfo *ai = result; ai != NULL; ai = ai->ai_next) {
		if (ai->ai_family != AF_INET6 || ai->ai_addrlen < sizeof(struct sockaddr_in6)) continue;
		struct in6_addr *addr = &((struct sockaddr_in6 *)ai->ai_addr)->sin6_addr;
		if (IN6_IS_ADDR_V4MAPPED(addr)) continue;
		memcpy(output, addr, 16);
		found = 1;
		break;
	}
	freeaddrinfo(result);
	return found;
}
*/
import "C"

import (
	"net/netip"
	"unsafe"
)

func init() {
	packetTunnelIPv6 = func(ip netip.Addr) netip.Addr {
		if !ip.Is4() {
			return netip.Addr{}
		}
		literal := C.CString(ip.String())
		defer C.free(unsafe.Pointer(literal))
		var addr [16]byte
		if C.ackwrap_synthesize(literal, (*C.uchar)(unsafe.Pointer(&addr[0]))) == 0 {
			return netip.Addr{}
		}
		return netip.AddrFrom16(addr)
	}
}
