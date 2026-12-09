#include "std.h"

#include <mstcpip.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <icmpapi.h>
#include <stdlib.h>
#include "emul.h"
#include "spectranet.h"
#include "z80.h"
#include <stdarg.h>

#include <stdio.h>
#include <string.h>

// funcs.h is pulled into the precompiled header before ROM_MODE is declared.
// This module only needs the Port #EF logger, so declare that API directly.
void log_port_ef(unsigned char val, unsigned cpu);

#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "iphlpapi.lib")

namespace
{
    // Mirror Spectranet diagnostics to the emulator's port #EF log.
    // The existing [DEBUG] PortEFMainEnabled switch controls file capture.
    static void spectranet_debug_printf(const char* format, ...)
    {
        char buffer[512];
        va_list args;
        va_start(args, format);
        vsnprintf(buffer, sizeof(buffer), format, args);
        va_end(args);
        buffer[sizeof(buffer) - 1] = 0;

        // Emulator diagnostics belong to the host console only. Port EF is reserved
        // for bytes explicitly written by the emulated Z80 program.
        printf("%s", buffer);
        fflush(stdout);
    }

    enum
    {
        PAGE_SIZE = 0x1000,
        FLASH_PAGE_COUNT = 0x20,
        SRAM_PAGE_COUNT = 0x20,
        W5100_REGISTER_SIZE = 0x0800,
        W5100_BUFFER_PAGE_FIRST = 0x44,
        W5100_BUFFER_PAGE_LAST = 0x47,
        W5100_SOCKET_COUNT = 4,
        W5100_SOCKET_BASE = 0x0400,
        W5100_SOCKET_STRIDE = 0x0100,
        W5100_SOCKET_REG_SIZE = 0x0030,
        W5100_SOCKET_BUFFER_SIZE = 0x0800,

        W5100_MR = 0x0000,
        W5100_IR = 0x0015,
        W5100_IMR = 0x0016,
        W5100_RTR0 = 0x0017,
        W5100_RCR = 0x0019,
        W5100_RMSR = 0x001A,
        W5100_TMSR = 0x001B,

        SN_MR = 0x00,
        SN_CR = 0x01,
        SN_IR = 0x02,
        SN_SR = 0x03,
        SN_PORT0 = 0x04,
        SN_DHAR0 = 0x06,
        SN_DIPR0 = 0x0C,
        SN_DPORT0 = 0x10,
        SN_PROTO = 0x14,
        SN_TX_FSR0 = 0x20,
        SN_TX_RD0 = 0x22,
        SN_TX_WR0 = 0x24,
        SN_RX_RSR0 = 0x26,
        SN_RX_RD0 = 0x28,
        SN_RX_WR0 = 0x2A,

        SN_CR_OPEN = 0x01,
        SN_CR_LISTEN = 0x02,
        SN_CR_CONNECT = 0x04,
        SN_CR_DISCON = 0x08,
        SN_CR_CLOSE = 0x10,
        SN_CR_SEND = 0x20,
        SN_CR_SEND_MAC = 0x21,
        SN_CR_SEND_KEEP = 0x22,
        SN_CR_RECV = 0x40,

        SN_IR_CON = 0x01,
        SN_IR_DISCON = 0x02,
        SN_IR_RECV = 0x04,
        SN_IR_TIMEOUT = 0x08,
        SN_IR_SEND_OK = 0x10,

        SN_SR_CLOSED = 0x00,
        SN_SR_INIT = 0x13,
        SN_SR_LISTEN = 0x14,
        SN_SR_SYNSENT = 0x15,
        SN_SR_ESTABLISHED = 0x17,
        SN_SR_FIN_WAIT = 0x18,
        SN_SR_CLOSE_WAIT = 0x1C,
        SN_SR_UDP = 0x22,
        SN_SR_IPRAW = 0x32,
        SN_SR_MACRAW = 0x42,

        // Winsock shutdown() direction constant; SD_SEND is 1.
        SOCKET_SHUTDOWN_SEND = 1
    };

    struct socket_state
    {
        SOCKET handle;
        bool connecting;
        bool listening;
        bool disconnecting;
        bool send_pending;
        unsigned short send_remaining;
        DWORD connect_started;
        DWORD disconnect_started;
        unsigned short rx_write;
        unsigned short rx_size;
        unsigned short rx_committed;
        bool keepalive_pending;
        DWORD keepalive_started;
        DWORD keepalive_wait_ms;
    };

    static bool g_enabled = false;
    static bool g_network_enabled = true;
    static bool g_winsock_started = false;
    static bool g_socket_handles_initialized = false;
    static unsigned char g_page_a = 0;
    static unsigned char g_page_b = 0;
    static unsigned char g_control = 0;
    static unsigned short g_trap_address = 0;
    static bool g_trap_low_pending = false;
    static bool g_trap_valid = false;
    static bool g_trap_fired = false;
    static bool g_trap_in_nmi = false;
    static bool g_trap_skip_once = false;
    static bool g_exec_status_clear_pending = false;
    static bool g_pagein_pending = false;
    static bool g_pageout_pending = false;
    static bool g_tnfs_init_logged = false;
    static bool g_tnfs_trace_active = false;
    static unsigned g_tnfs_trace_count = 0;
    static bool g_tnfs_io_trace_active = false;
    static unsigned g_tnfs_io_trace_count = 0;

    enum flash_chip_type
    {
        FLASH_CHIP_AMD_29F010,
        FLASH_CHIP_SST_39SF010A
    };

    enum flash_command_state
    {
        FLASH_CMD_IDLE,
        FLASH_CMD_UNLOCK1,
        FLASH_CMD_UNLOCK2,
        FLASH_CMD_PROGRAM,
        FLASH_CMD_ERASE_UNLOCK1,
        FLASH_CMD_ERASE_UNLOCK2,
        FLASH_CMD_ERASE_CONFIRM
    };

    static flash_chip_type g_flash_chip = FLASH_CHIP_SST_39SF010A;
    static flash_command_state g_flash_command = FLASH_CMD_IDLE;
    static bool g_flash_id_mode = false;
    static bool g_flash_dirty = false;
    static char g_flash_image_path[MAX_PATH] = "spectranet.rom";

    static unsigned char g_flash[FLASH_PAGE_COUNT * PAGE_SIZE];
    static unsigned char g_sram[SRAM_PAGE_COUNT * PAGE_SIZE];
    static unsigned char g_w5100_registers[W5100_REGISTER_SIZE];
    static bool g_w5100_irq_asserted = false;
    // Host-selected default gateway is kept separately because Spectranet
    // firmware may write its own (often unconfigured) GAR values during boot.
    static unsigned char g_host_gateway[4];
    static bool g_host_gateway_valid = false;
    static unsigned char g_host_ipv4[4];
    static unsigned char g_host_subnet[4];
    static unsigned char g_host_dns[8];
    static bool g_host_network_config_valid = false;
    static unsigned char g_w5100_buffers[4 * PAGE_SIZE];
    static socket_state g_sockets[W5100_SOCKET_COUNT];

    static void initialize_socket_handles()
    {
        if (g_socket_handles_initialized)
            return;
        for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
        {
            g_sockets[i].handle = INVALID_SOCKET;
            g_sockets[i].connecting = false;
            g_sockets[i].listening = false;
            g_sockets[i].disconnecting = false;
            g_sockets[i].send_pending = false;
            g_sockets[i].send_remaining = 0;
            g_sockets[i].connect_started = 0;
            g_sockets[i].disconnect_started = 0;
            g_sockets[i].rx_write = 0;
            g_sockets[i].rx_size = 0;
            g_sockets[i].rx_committed = 0;
            g_sockets[i].keepalive_pending = false;
            g_sockets[i].keepalive_started = 0;
            g_sockets[i].keepalive_wait_ms = 0;
        }
        g_socket_handles_initialized = true;
    }

    static void close_socket_handle(unsigned socket)
    {
        socket_state& state = g_sockets[socket];
        if (state.handle != INVALID_SOCKET)
        {
            closesocket(state.handle);
            state.handle = INVALID_SOCKET;
        }
        state.connecting = false;
        state.listening = false;
        state.disconnecting = false;
        state.send_pending = false;
        state.send_remaining = 0;
        state.connect_started = 0;
        state.disconnect_started = 0;
        state.keepalive_pending = false;
        state.keepalive_started = 0;
        state.keepalive_wait_ms = 0;
    }

    static unsigned char* socket_registers(unsigned socket)
    {
        return g_w5100_registers + W5100_SOCKET_BASE +
            socket * W5100_SOCKET_STRIDE;
    }

    static unsigned short read_be16(const unsigned char* p)
    {
        return (unsigned short)(((unsigned short)p[0] << 8) | p[1]);
    }

    static void write_be16(unsigned char* p, unsigned short value)
    {
        p[0] = (unsigned char)(value >> 8);
        p[1] = (unsigned char)value;
    }

    static unsigned short tx_buffer_base(unsigned socket)
    {
        return (unsigned short)(socket * W5100_SOCKET_BUFFER_SIZE);
    }

    static unsigned short rx_buffer_base(unsigned socket)
    {
        return (unsigned short)(0x2000 + socket * W5100_SOCKET_BUFFER_SIZE);
    }

    static void ring_copy_out(unsigned base, unsigned short pointer,
        unsigned char* destination, unsigned count)
    {
        for (unsigned i = 0; i < count; ++i)
            destination[i] = g_w5100_buffers[base + ((pointer + i) & 0x07FF)];
    }

    static void ring_copy_in(unsigned base, unsigned short pointer,
        const unsigned char* source, unsigned count)
    {
        for (unsigned i = 0; i < count; ++i)
            g_w5100_buffers[base + ((pointer + i) & 0x07FF)] = source[i];
    }

    static SOCKET create_nonblocking_socket(int type)
    {
        SOCKET s = socket(AF_INET, type, type == SOCK_STREAM ? IPPROTO_TCP : IPPROTO_UDP);
        if (s == INVALID_SOCKET)
            return INVALID_SOCKET;

        // Multiple W5100 sockets may legitimately use the same local UDP
        // port. Windows otherwise rejects the second bind with WSAEADDRINUSE,
        // which makes the emulated hardware report a false Sn_IR_TIMEOUT.
        // Match the W5100 socket model by allowing UDP port sharing.
        if (type == SOCK_DGRAM)
        {
            BOOL reuse_address = TRUE;
            if (setsockopt(s, SOL_SOCKET, SO_REUSEADDR,
                (const char*)&reuse_address, sizeof(reuse_address)) == SOCKET_ERROR)
            {
                closesocket(s);
                return INVALID_SOCKET;
            }

            // W5100 UDP sockets can transmit to limited and global broadcast
            // addresses. Windows requires SO_BROADCAST for DHCP DISCOVER
            // (255.255.255.255:67); without it sendto fails with WSAEACCES.
            BOOL allow_broadcast = TRUE;
            if (setsockopt(s, SOL_SOCKET, SO_BROADCAST,
                (const char*)&allow_broadcast, sizeof(allow_broadcast)) == SOCKET_ERROR)
            {
                closesocket(s);
                return INVALID_SOCKET;
            }
        }

        u_long nonblocking = 1;
        if (ioctlsocket(s, FIONBIO, &nonblocking) == SOCKET_ERROR)
        {
            closesocket(s);
            return INVALID_SOCKET;
        }
        return s;
    }

    static bool bind_local_port(SOCKET s, unsigned char* sn)
    {
        sockaddr_in local;
        memset(&local, 0, sizeof(local));
        local.sin_family = AF_INET;
        local.sin_addr.s_addr = htonl(INADDR_ANY);
        local.sin_port = htons(read_be16(sn + SN_PORT0));
        return bind(s, (sockaddr*)&local, sizeof(local)) != SOCKET_ERROR;
    }

    static void update_common_interrupts()
    {
        // Common IR socket bits mirror Sn_IR being non-zero. On the classic
        // W5100, the physical active-low /INT output is gated by common IMR;
        // the socket-register range at +2C..+2F is reserved, not Sn_IMR.
        unsigned char socket_bits = 0;
        for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
        {
            // Every implemented Sn_IR cause, including SEND_OK, raises
            // the socket summary bit in the common IR register. The common
            // IMR then gates the physical active-low /INT output.
            if (socket_registers(i)[SN_IR] != 0)
                socket_bits |= (unsigned char)(1U << i);
        }
        g_w5100_registers[W5100_IR] =
            (unsigned char)((g_w5100_registers[W5100_IR] & 0xE0) | socket_bits);

        const unsigned char common_ir = g_w5100_registers[W5100_IR];
        const unsigned char common_imr = g_w5100_registers[W5100_IMR];
        const bool asserted = (common_ir & common_imr) != 0;

        if (asserted != g_w5100_irq_asserted)
        {
            g_w5100_irq_asserted = asserted;
            spectranet_debug_printf(
                "Spectranet: W5100 /INT %s IR=%02X IMR=%02X "
                "S0_IR=%02X S1_IR=%02X S2_IR=%02X S3_IR=%02X\n",
                asserted ? "ASSERTED" : "DEASSERTED",
                common_ir, common_imr,
                socket_registers(0)[SN_IR], socket_registers(1)[SN_IR],
                socket_registers(2)[SN_IR], socket_registers(3)[SN_IR]);
        }
    }

    static void set_socket_interrupt(unsigned socket, unsigned char bits)
    {
        unsigned char* sn = socket_registers(socket);
        sn[SN_IR] |= bits;
        update_common_interrupts();
    }

    static unsigned long w5100_retry_timeout_ms()
    {
        const unsigned short retry_time =
            read_be16(g_w5100_registers + W5100_RTR0);
        const unsigned retries = (unsigned)g_w5100_registers[W5100_RCR] + 1;
        // RTR units are 100 microseconds; Windows timer resolution is milliseconds.
        return (unsigned long)(((unsigned long)retry_time * retries + 9) / 10);
    }

    static void update_rx_size(unsigned socket)
    {
        unsigned char* sn = socket_registers(socket);
        write_be16(sn + SN_RX_RSR0, g_sockets[socket].rx_size);
        write_be16(sn + SN_RX_WR0, g_sockets[socket].rx_write);
    }

    static void update_tx_free(unsigned socket)
    {
        unsigned char* sn = socket_registers(socket);
        const unsigned short wr = read_be16(sn + SN_TX_WR0);
        const unsigned short rd = read_be16(sn + SN_TX_RD0);
        const unsigned used = (unsigned short)(wr - rd) & 0xFFFF;
        const unsigned short free_size = used >= W5100_SOCKET_BUFFER_SIZE ? 0 :
            (unsigned short)(W5100_SOCKET_BUFFER_SIZE - used);
        write_be16(sn + SN_TX_FSR0, free_size);
    }

    static bool update_host_gateway()
    {
        memset(g_host_gateway, 0, sizeof(g_host_gateway));
        memset(g_host_ipv4, 0, sizeof(g_host_ipv4));
        memset(g_host_subnet, 0, sizeof(g_host_subnet));
        memset(g_host_dns, 0, sizeof(g_host_dns));
        g_host_gateway_valid = false;
        g_host_network_config_valid = false;

        ULONG buffer_size = 0;
        ULONG result = GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS,
            0, 0, &buffer_size);
        if (result != ERROR_BUFFER_OVERFLOW || !buffer_size)
            return false;

        IP_ADAPTER_ADDRESSES* adapters =
            (IP_ADAPTER_ADDRESSES*)malloc(buffer_size);
        if (!adapters)
            return false;

        result = GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS,
            0, adapters, &buffer_size);
        if (result != NO_ERROR)
        {
            free(adapters);
            return false;
        }

        bool found = false;
        bool selected_wifi = false;
        // Prefer an active Wi-Fi interface; fall back to another active
        // interface with an IPv4 default gateway.
        for (unsigned pass = 0; pass < 2 && !found; ++pass)
        {
            for (IP_ADAPTER_ADDRESSES* adapter = adapters;
                adapter && !found; adapter = adapter->Next)
            {
                if (adapter->OperStatus != IfOperStatusUp)
                    continue;
                const bool is_wifi = adapter->IfType == IF_TYPE_IEEE80211;
                if ((pass == 0 && !is_wifi) || (pass == 1 && is_wifi))
                    continue;

                for (IP_ADAPTER_GATEWAY_ADDRESS_LH* gateway =
                    adapter->FirstGatewayAddress;
                    gateway; gateway = gateway->Next)
                {
                    if (!gateway->Address.lpSockaddr ||
                        gateway->Address.lpSockaddr->sa_family != AF_INET)
                        continue;

                    const sockaddr_in* address =
                        (const sockaddr_in*)gateway->Address.lpSockaddr;
                    if (!address->sin_addr.s_addr)
                        continue;

                    memcpy(g_host_gateway, &address->sin_addr.s_addr, 4);
                    g_host_gateway_valid = true;

                    // Capture the same adapter's IPv4 address and prefix so
                    // the original firmware can use a valid static config.
                    for (IP_ADAPTER_UNICAST_ADDRESS_LH* unicast =
                        adapter->FirstUnicastAddress;
                        unicast; unicast = unicast->Next)
                    {
                        if (!unicast->Address.lpSockaddr ||
                            unicast->Address.lpSockaddr->sa_family != AF_INET)
                            continue;
                        const sockaddr_in* local =
                            (const sockaddr_in*)unicast->Address.lpSockaddr;
                        const unsigned char* octets =
                            (const unsigned char*)&local->sin_addr.s_addr;
                        if (!local->sin_addr.s_addr ||
                            octets[0] == 127 || octets[0] == 169)
                            continue;

                        memcpy(g_host_ipv4, &local->sin_addr.s_addr, 4);
                        const unsigned prefix = unicast->OnLinkPrefixLength;
                        unsigned long mask = prefix == 0 ? 0UL :
                            (0xFFFFFFFFUL << (32 - (prefix > 32 ? 32 : prefix)));
                        mask = htonl(mask);
                        memcpy(g_host_subnet, &mask, 4);
                        g_host_network_config_valid = true;
                        break;
                    }

                    // Prefer the adapter's configured DNS servers; the
                    // gateway is a practical fallback for home routers.
                    unsigned dns_count = 0;
                    for (IP_ADAPTER_DNS_SERVER_ADDRESS_XP* dns =
                        adapter->FirstDnsServerAddress;
                        dns && dns_count < 2; dns = dns->Next)
                    {
                        if (!dns->Address.lpSockaddr ||
                            dns->Address.lpSockaddr->sa_family != AF_INET)
                            continue;
                        const sockaddr_in* dns_address =
                            (const sockaddr_in*)dns->Address.lpSockaddr;
                        if (!dns_address->sin_addr.s_addr)
                            continue;
                        memcpy(g_host_dns + dns_count * 4,
                            &dns_address->sin_addr.s_addr, 4);
                        ++dns_count;
                    }
                    if (dns_count == 0)
                    {
                        memcpy(g_host_dns, g_host_gateway, 4);
                        memcpy(g_host_dns + 4, g_host_gateway, 4);
                    }
                    else if (dns_count == 1)
                        memcpy(g_host_dns + 4, g_host_dns, 4);

                    selected_wifi = is_wifi;
                    found = true;
                    break;
                }
            }
        }

        free(adapters);
        if (found)
        {
            spectranet_debug_printf(
                "Spectranet: host default gateway %u.%u.%u.%u (%s)\n",
                g_host_gateway[0], g_host_gateway[1],
                g_host_gateway[2], g_host_gateway[3],
                selected_wifi ? "active Wi-Fi" : "fallback interface");
            if (g_host_network_config_valid)
            {
                spectranet_debug_printf(
                    "Spectranet: host IPv4 %u.%u.%u.%u subnet %u.%u.%u.%u DNS %u.%u.%u.%u\n",
                    g_host_ipv4[0], g_host_ipv4[1], g_host_ipv4[2], g_host_ipv4[3],
                    g_host_subnet[0], g_host_subnet[1], g_host_subnet[2], g_host_subnet[3],
                    g_host_dns[0], g_host_dns[1], g_host_dns[2], g_host_dns[3]);
            }
        }
        else
            spectranet_debug_printf(
                "Spectranet: no active IPv4 default gateway found\n");
        return found;
    }

    // The upstream R1002.1 firmware always runs F_inetinit from the TNFS
    // module. If the Flash config page is erased, INIT_STATICIP is 1 (the
    // erased bit value) and the firmware installs FF-filled addresses.
    // Seed only a completely blank config block with the active host adapter
    // settings. This is a volatile emulation default: it is not marked dirty
    // and is never written back to the user's Flash image automatically.
    static void initialize_default_flash_network_config()
    {
        if (!g_host_network_config_valid || !g_host_gateway_valid)
        {
            spectranet_debug_printf(
                "Spectranet: no complete host IPv4 config; blank Flash config left untouched\n");
            return;
        }

        const unsigned base = 0x1FF00; // page 1F, final 256-byte config block
        for (unsigned i = 0; i < 0x2C; ++i)
        {
            if (g_flash[base + i] != 0xFF)
            {
                spectranet_debug_printf(
                    "Spectranet: Flash network config is present; preserving user settings\n");
                return;
            }
        }

        memcpy(g_flash + base + 0x00, g_host_gateway, 4);
        memcpy(g_flash + base + 0x04, g_host_subnet, 4);
        // Locally administered, unicast MAC for the virtual adapter.
        const unsigned char virtual_mac[6] = { 0x02, 0x50, 0x31, 0x40, 0x00, 0x01 };
        memcpy(g_flash + base + 0x08, virtual_mac, sizeof(virtual_mac));
        memcpy(g_flash + base + 0x0E, g_host_ipv4, 4);
        g_flash[base + 0x12] = 0x02; // INIT_STATICIP is bit number 1 (BIT 1, not a mask)
        memcpy(g_flash + base + 0x13, "PROJECT140", 10);
        g_flash[base + 0x1D] = 0;
        memcpy(g_flash + base + 0x24, g_host_dns, 8);

        spectranet_debug_printf(
            "Spectranet: blank Flash network config initialized in RAM (static host adapter settings)\n");
        spectranet_debug_printf(
            "Spectranet: volatile config IP=%u.%u.%u.%u MASK=%u.%u.%u.%u GW=%u.%u.%u.%u DNS=%u.%u.%u.%u FLAGS=%02X MAC=%02X:%02X:%02X:%02X:%02X:%02X\n",
            g_flash[base + 0x0E], g_flash[base + 0x0F],
            g_flash[base + 0x10], g_flash[base + 0x11],
            g_flash[base + 0x04], g_flash[base + 0x05],
            g_flash[base + 0x06], g_flash[base + 0x07],
            g_flash[base + 0x00], g_flash[base + 0x01],
            g_flash[base + 0x02], g_flash[base + 0x03],
            g_flash[base + 0x24], g_flash[base + 0x25],
            g_flash[base + 0x26], g_flash[base + 0x27],
            g_flash[base + 0x12],
            g_flash[base + 0x08], g_flash[base + 0x09],
            g_flash[base + 0x0A], g_flash[base + 0x0B],
            g_flash[base + 0x0C], g_flash[base + 0x0D]);
    }

    static unsigned short icmp_checksum(const unsigned char* data,
        unsigned length)
    {
        unsigned long sum = 0;
        for (unsigned i = 0; i + 1 < length; i += 2)
            sum += ((unsigned long)data[i] << 8) | data[i + 1];
        if (length & 1)
            sum += (unsigned long)data[length - 1] << 8;
        while (sum >> 16)
            sum = (sum & 0xFFFF) + (sum >> 16);
        return (unsigned short)~sum;
    }

    // Translate a guest W5100 IPRAW/ICMP SEND into a Windows ICMP Echo
    // request. W5100 RX data is returned in its six-byte packet-info format:
    // source IPv4 address, ICMP data length, then the ICMP message.
    static bool w5100_send_ipraw(unsigned socket)
    {
        unsigned char* sn = socket_registers(socket);
        const unsigned short wr = read_be16(sn + SN_TX_WR0);
        const unsigned short rd = read_be16(sn + SN_TX_RD0);
        const unsigned short count = (unsigned short)(wr - rd);
        if (sn[SN_PROTO] != 1 || count < 8 ||
            count > W5100_SOCKET_BUFFER_SIZE)
            return false;

        unsigned char request[W5100_SOCKET_BUFFER_SIZE];
        ring_copy_out(tx_buffer_base(socket), rd, request, count);
        if (request[0] != 8 || request[1] != 0)
            return false;

        IPAddr destination = 0;
        memcpy(&destination, sn + SN_DIPR0, 4);
        if (!destination)
            return false;

        HANDLE icmp = IcmpCreateFile();
        if (icmp == INVALID_HANDLE_VALUE)
            return false;

        unsigned char reply_storage[4096];
        memset(reply_storage, 0, sizeof(reply_storage));
        const DWORD payload_size = count - 8;
        const DWORD replies = IcmpSendEcho(icmp, destination,
            request + 8, payload_size, 0, reply_storage,
            sizeof(reply_storage), 1500);
        const DWORD error = replies ? NO_ERROR : GetLastError();

        if (!replies)
        {
            IcmpCloseHandle(icmp);
            if (error == IP_REQ_TIMED_OUT || error == ERROR_TIMEOUT)
            {
                // The request was issued; no Echo Reply arrived before timeout.
                write_be16(sn + SN_TX_RD0, wr);
                update_tx_free(socket);
                spectranet_debug_printf(
                    "Spectranet: W5100 IPRAW ICMP request timed out (%u)\n",
                    error);
                return true;
            }
            spectranet_debug_printf(
                "Spectranet: W5100 IPRAW ICMP API failed (%u)\n", error);
            return false;
        }

        PICMP_ECHO_REPLY reply = (PICMP_ECHO_REPLY)reply_storage;
        if (reply->Status != IP_SUCCESS ||
            (unsigned)reply->DataSize + 8 + 6 > W5100_SOCKET_BUFFER_SIZE)
        {
            IcmpCloseHandle(icmp);
            write_be16(sn + SN_TX_RD0, wr);
            update_tx_free(socket);
            spectranet_debug_printf(
                "Spectranet: W5100 IPRAW ICMP reply status=%u\n",
                reply->Status);
            return true;
        }

        unsigned char packet_info[6];
        memcpy(packet_info, &reply->Address, 4);
        write_be16(packet_info + 4, (unsigned short)(reply->DataSize + 8));

        unsigned char echo_reply[2048];
        echo_reply[0] = 0; // ICMP Echo Reply
        echo_reply[1] = 0;
        echo_reply[2] = 0;
        echo_reply[3] = 0;
        echo_reply[4] = request[4];
        echo_reply[5] = request[5];
        echo_reply[6] = request[6];
        echo_reply[7] = request[7];
        if (reply->DataSize)
            memcpy(echo_reply + 8, reply->Data, reply->DataSize);
        const unsigned short checksum =
            icmp_checksum(echo_reply, (unsigned)reply->DataSize + 8);
        write_be16(echo_reply + 2, checksum);
        IcmpCloseHandle(icmp);

        const unsigned total = 6 + (unsigned)reply->DataSize + 8;
        if (g_sockets[socket].rx_size + total > W5100_SOCKET_BUFFER_SIZE)
            return false;

        const unsigned base = rx_buffer_base(socket);
        ring_copy_in(base, g_sockets[socket].rx_write, packet_info, 6);
        g_sockets[socket].rx_write =
            (unsigned short)(g_sockets[socket].rx_write + 6);
        ring_copy_in(base, g_sockets[socket].rx_write, echo_reply,
            (unsigned)reply->DataSize + 8);
        g_sockets[socket].rx_write = (unsigned short)(
            g_sockets[socket].rx_write + reply->DataSize + 8);
        g_sockets[socket].rx_size =
            (unsigned short)(g_sockets[socket].rx_size + total);
        update_rx_size(socket);

        write_be16(sn + SN_TX_RD0, wr);
        update_tx_free(socket);
        set_socket_interrupt(socket, SN_IR_RECV);
        spectranet_debug_printf(
            "Spectranet: W5100 IPRAW ICMP reply from %u.%u.%u.%u (%u bytes)\n",
            packet_info[0], packet_info[1], packet_info[2], packet_info[3],
            (unsigned)reply->DataSize + 8);
        return true;
    }

    static void w5100_reset()
    {
        initialize_socket_handles();
        if (g_winsock_started)
        {
            for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
                close_socket_handle(i);
        }

        memset(g_w5100_registers, 0, sizeof(g_w5100_registers));
        memset(g_w5100_buffers, 0, sizeof(g_w5100_buffers));

        for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
        {
            socket_state& state = g_sockets[i];
            state.connecting = false;
            state.listening = false;
            state.disconnecting = false;
            state.send_pending = false;
            state.send_remaining = 0;
            state.connect_started = 0;
            state.disconnect_started = 0;
            state.rx_write = 0;
            state.rx_size = 0;
            state.rx_committed = 0;
            state.keepalive_pending = false;
            state.keepalive_started = 0;
            state.keepalive_wait_ms = 0;

            unsigned char* sn = socket_registers(i);
            sn[SN_SR] = SN_SR_CLOSED;
            write_be16(sn + SN_TX_FSR0, W5100_SOCKET_BUFFER_SIZE);
        }

        // W5100 VERSIONR is a read-only register and identifies the chip.
        g_w5100_registers[0x0022] = 0x51;
        g_w5100_registers[W5100_RTR0] = 0x07;
        g_w5100_registers[W5100_RTR0 + 1] = 0xD0;
        g_w5100_registers[W5100_RCR] = 0x08;
        g_w5100_registers[W5100_RMSR] = 0x55;
        g_w5100_registers[W5100_TMSR] = 0x55;
        update_host_gateway();
        update_common_interrupts();
    }

    static bool start_tcp_keepalive(socket_state& state)
    {
        if (state.handle == INVALID_SOCKET)
            return false;

        BOOL enabled = TRUE;
        if (setsockopt(state.handle, SOL_SOCKET, SO_KEEPALIVE,
            (const char*)&enabled, sizeof(enabled)) == SOCKET_ERROR)
            return false;

        const unsigned short retry_time =
            read_be16(g_w5100_registers + W5100_RTR0);
        const ULONG interval_ms = (ULONG)(((unsigned)retry_time + 9) / 10 > 0 ?
            ((unsigned)retry_time + 9) / 10 : 1);
        DWORD retry_count = 10; // Windows default when TCP_KEEPCNT is unavailable.
#ifdef TCP_KEEPCNT
        const DWORD requested_retry_count =
            (DWORD)g_w5100_registers[W5100_RCR] + 1;
        if (setsockopt(state.handle, IPPROTO_TCP, TCP_KEEPCNT,
            (const char*)&requested_retry_count,
            sizeof(requested_retry_count)) == 0)
            retry_count = requested_retry_count;
#endif
        tcp_keepalive settings;
        settings.onoff = 1;
        settings.keepalivetime = 1;
        settings.keepaliveinterval = interval_ms;

        DWORD returned = 0;
        if (WSAIoctl(state.handle, SIO_KEEPALIVE_VALS,
            &settings, sizeof(settings), 0, 0, &returned, 0, 0) == SOCKET_ERROR)
        {
            enabled = FALSE;
            setsockopt(state.handle, SOL_SOCKET, SO_KEEPALIVE,
                (const char*)&enabled, sizeof(enabled));
            return false;
        }

        state.keepalive_pending = true;
        state.keepalive_started = GetTickCount();
        // Wait for the configured probe train plus one interval for Winsock
        // to publish a terminal socket error. Windows may fall back to 10 probes.
        state.keepalive_wait_ms = 1 + interval_ms * (retry_count + 1);
        return true;
    }

    static void w5100_socket_command(unsigned socket, unsigned char command)
    {
        unsigned char* sn = socket_registers(socket);
        socket_state& state = g_sockets[socket];
        const unsigned char mode = sn[SN_MR] & 0x0F;

        spectranet_debug_printf(
            "Spectranet: W5100 S%u CMD=%02X MR=%02X SR=%02X LPORT=%u DIP=%u.%u.%u.%u:%u TX_WR=%04X TX_RD=%04X\n",
            socket, command, sn[SN_MR], sn[SN_SR], read_be16(sn + SN_PORT0),
            sn[SN_DIPR0], sn[SN_DIPR0 + 1], sn[SN_DIPR0 + 2], sn[SN_DIPR0 + 3],
            read_be16(sn + SN_DPORT0), read_be16(sn + SN_TX_WR0),
            read_be16(sn + SN_TX_RD0));

        switch (command)
        {
        case SN_CR_OPEN:
            close_socket_handle(socket);
            state.rx_write = state.rx_size = state.rx_committed = 0;
            write_be16(sn + SN_TX_RD0, 0);
            write_be16(sn + SN_TX_WR0, 0);
            write_be16(sn + SN_RX_RD0, 0);
            update_rx_size(socket);
            update_tx_free(socket);
            sn[SN_IR] = 0;
            update_common_interrupts();
            if (mode == 0x01) sn[SN_SR] = SN_SR_INIT;
            else if (mode == 0x02)
            {
                state.handle = create_nonblocking_socket(SOCK_DGRAM);
                if (state.handle != INVALID_SOCKET && bind_local_port(state.handle, sn))
                    sn[SN_SR] = SN_SR_UDP;
                else
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            else if (mode == 0x03) sn[SN_SR] = SN_SR_IPRAW;
            else if (mode == 0x04) sn[SN_SR] = SN_SR_MACRAW;
            else sn[SN_SR] = SN_SR_CLOSED;
            break;

        case SN_CR_LISTEN:
            if (sn[SN_SR] == SN_SR_INIT)
            {
                state.handle = create_nonblocking_socket(SOCK_STREAM);
                if (state.handle != INVALID_SOCKET &&
                    bind_local_port(state.handle, sn) &&
                    listen(state.handle, SOMAXCONN) != SOCKET_ERROR)
                {
                    state.listening = true;
                    sn[SN_SR] = SN_SR_LISTEN;
                }
                else
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            break;

        case SN_CR_CONNECT:
            if (sn[SN_SR] == SN_SR_INIT)
            {
                state.handle = create_nonblocking_socket(SOCK_STREAM);
                if (state.handle != INVALID_SOCKET && bind_local_port(state.handle, sn))
                {
                    sockaddr_in remote;
                    memset(&remote, 0, sizeof(remote));
                    remote.sin_family = AF_INET;
                    memcpy(&remote.sin_addr.s_addr, sn + SN_DIPR0, 4);
                    remote.sin_port = htons(read_be16(sn + SN_DPORT0));
                    int result = connect(state.handle, (sockaddr*)&remote, sizeof(remote));
                    if (result == 0)
                    {
                        sn[SN_SR] = SN_SR_ESTABLISHED;
                        set_socket_interrupt(socket, SN_IR_CON);
                    }
                    else if (WSAGetLastError() == WSAEWOULDBLOCK ||
                        WSAGetLastError() == WSAEINPROGRESS)
                    {
                        state.connecting = true;
                        state.connect_started = GetTickCount();
                        sn[SN_SR] = SN_SR_SYNSENT;
                    }
                    else
                    {
                        close_socket_handle(socket);
                        sn[SN_SR] = SN_SR_CLOSED;
                        set_socket_interrupt(socket, SN_IR_TIMEOUT);
                    }
                }
                else
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            break;

        case SN_CR_DISCON:
            if (sn[SN_SR] == SN_SR_ESTABLISHED && state.handle != INVALID_SOCKET)
            {
                if (shutdown(state.handle, SOCKET_SHUTDOWN_SEND) == 0)
                {
                    state.disconnecting = true;
                    state.disconnect_started = GetTickCount();
                    sn[SN_SR] = SN_SR_FIN_WAIT;
                    // W5100 reports DISCON when termination is requested.
                    set_socket_interrupt(socket, SN_IR_DISCON);
                }
                else
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            else if (sn[SN_SR] == SN_SR_CLOSE_WAIT && state.handle != INVALID_SOCKET)
            {
                shutdown(state.handle, SOCKET_SHUTDOWN_SEND);
                close_socket_handle(socket);
                sn[SN_SR] = SN_SR_CLOSED;
                set_socket_interrupt(socket, SN_IR_DISCON);
            }
            else if (sn[SN_SR] != SN_SR_CLOSED)
            {
                close_socket_handle(socket);
                sn[SN_SR] = SN_SR_CLOSED;
                set_socket_interrupt(socket, SN_IR_DISCON);
            }
            break;

        case SN_CR_CLOSE:
            close_socket_handle(socket);
            sn[SN_SR] = SN_SR_CLOSED;
            sn[SN_IR] = 0;
            update_common_interrupts();
            state.rx_write = state.rx_size = state.rx_committed = 0;
            write_be16(sn + SN_TX_RD0, 0);
            write_be16(sn + SN_TX_WR0, 0);
            write_be16(sn + SN_RX_RD0, 0);
            update_rx_size(socket);
            update_tx_free(socket);
            break;

        case SN_CR_SEND:
            if (sn[SN_SR] == SN_SR_IPRAW && mode == 0x03)
            {
                if (w5100_send_ipraw(socket))
                    set_socket_interrupt(socket, SN_IR_SEND_OK);
                else
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
            }
            else if (sn[SN_SR] == SN_SR_ESTABLISHED ||
                sn[SN_SR] == SN_SR_UDP)
            {
                const unsigned short wr = read_be16(sn + SN_TX_WR0);
                const unsigned short rd = read_be16(sn + SN_TX_RD0);
                const unsigned short count = (unsigned short)(wr - rd);
                if (count && count <= W5100_SOCKET_BUFFER_SIZE)
                {
                    state.send_remaining = count;
                    state.send_pending = true;
                }
                else if (!count)
                    set_socket_interrupt(socket, SN_IR_SEND_OK);
            }
            else
                set_socket_interrupt(socket, SN_IR_TIMEOUT);
            break;

        case SN_CR_SEND_MAC:
            if (sn[SN_SR] == SN_SR_UDP)
            {
                const unsigned short wr = read_be16(sn + SN_TX_WR0);
                const unsigned short rd = read_be16(sn + SN_TX_RD0);
                const unsigned short count = (unsigned short)(wr - rd);
                if (count && count <= W5100_SOCKET_BUFFER_SIZE)
                {
                    state.send_remaining = count;
                    state.send_pending = true;
                }
                else if (!count)
                    set_socket_interrupt(socket, SN_IR_SEND_OK);
            }
            else
                set_socket_interrupt(socket, SN_IR_TIMEOUT);
            break;

        case SN_CR_SEND_KEEP:
            // SEND_KEEP is a TCP keepalive probe, not a SEND of TX-buffer data.
            // Use Winsock's TCP keepalive machinery so no application byte is
            // injected into the emulated TCP stream.
            if (sn[SN_SR] == SN_SR_ESTABLISHED && !state.keepalive_pending)
            {
                if (!start_tcp_keepalive(state))
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
            }
            else
                set_socket_interrupt(socket, SN_IR_TIMEOUT);
            break;

        case SN_CR_RECV:
        {
            const unsigned short new_rd = read_be16(sn + SN_RX_RD0);
            const unsigned short old_committed = state.rx_committed;
            const unsigned short old_size = state.rx_size;
            const unsigned short consumed = (unsigned short)(new_rd - old_committed);
            const unsigned short actual = consumed > old_size ?
                old_size : consumed;
            state.rx_size = (unsigned short)(old_size - actual);
            state.rx_committed = new_rd;
            update_rx_size(socket);
            if (sn[SN_SR] == SN_SR_UDP)
            {
                spectranet_debug_printf(
                    "Spectranet: W5100 S%u UDP RECV old_rd=%04X new_rd=%04X "
                    "delta=%u consumed=%u old_size=%u remaining=%u\n",
                    socket, old_committed, new_rd, consumed, actual,
                    old_size, state.rx_size);
            }
            // W5100 reasserts RECV when unread data remains after RECV.
            if (state.rx_size)
                set_socket_interrupt(socket, SN_IR_RECV);
            break;
        }

        default:
            break;
        }

        sn[SN_CR] = 0;
        spectranet_debug_printf(
            "Spectranet: W5100 S%u result SR=%02X IR=%02X RX_RSR=%u TX_FSR=%u\n",
            socket, sn[SN_SR], sn[SN_IR], read_be16(sn + SN_RX_RSR0),
            read_be16(sn + SN_TX_FSR0));
    }

    static void w5100_service_socket(unsigned socket)
    {
        socket_state& state = g_sockets[socket];
        unsigned char* sn = socket_registers(socket);
        if (state.handle == INVALID_SOCKET)
            return;

        if (state.connecting)
        {
            const DWORD elapsed = (DWORD)(GetTickCount() - state.connect_started);
            if ((unsigned long)elapsed >= w5100_retry_timeout_ms())
            {
                close_socket_handle(socket);
                sn[SN_SR] = SN_SR_CLOSED;
                set_socket_interrupt(socket, SN_IR_TIMEOUT);
                return;
            }

            fd_set writable, errors;
            FD_ZERO(&writable);
            FD_ZERO(&errors);
            FD_SET(state.handle, &writable);
            FD_SET(state.handle, &errors);
            timeval timeout = { 0, 0 };
            if (select(0, 0, &writable, &errors, &timeout) > 0)
            {
                int error = 0;
                int length = sizeof(error);
                getsockopt(state.handle, SOL_SOCKET, SO_ERROR, (char*)&error, &length);
                state.connecting = false;
                if (!error)
                {
                    sn[SN_SR] = SN_SR_ESTABLISHED;
                    set_socket_interrupt(socket, SN_IR_CON);
                }
                else
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
        }

        if (state.listening && state.handle != INVALID_SOCKET)
        {
            sockaddr_in remote;
            int remote_length = sizeof(remote);
            SOCKET accepted = accept(state.handle, (sockaddr*)&remote, &remote_length);
            if (accepted != INVALID_SOCKET)
            {
                u_long nonblocking = 1;
                ioctlsocket(accepted, FIONBIO, &nonblocking);
                close_socket_handle(socket);
                state.handle = accepted;
                state.listening = false;
                sn[SN_SR] = SN_SR_ESTABLISHED;
                set_socket_interrupt(socket, SN_IR_CON);
                memcpy(sn + SN_DIPR0, &remote.sin_addr.s_addr, 4);
                write_be16(sn + SN_DPORT0, ntohs(remote.sin_port));
            }
        }

        if (state.handle == INVALID_SOCKET)
            return;

        if (state.keepalive_pending)
        {
            const DWORD elapsed = (DWORD)(GetTickCount() - state.keepalive_started);
            if (elapsed >= state.keepalive_wait_ms)
            {
                int socket_error = 0;
                int error_length = sizeof(socket_error);
                getsockopt(state.handle, SOL_SOCKET, SO_ERROR,
                    (char*)&socket_error, &error_length);

                char peek_byte = 0;
                const int peek_result = recv(state.handle, &peek_byte, 1, MSG_PEEK);
                const int peek_error = peek_result == SOCKET_ERROR ?
                    WSAGetLastError() : 0;
                const bool dead = socket_error != 0 || peek_result == 0 ||
                    (peek_result == SOCKET_ERROR && peek_error != WSAEWOULDBLOCK);

                state.keepalive_pending = false;
                state.keepalive_wait_ms = 0;
                BOOL disabled = FALSE;
                setsockopt(state.handle, SOL_SOCKET, SO_KEEPALIVE,
                    (const char*)&disabled, sizeof(disabled));

                if (dead)
                {
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                    return;
                }
                set_socket_interrupt(socket, SN_IR_SEND_OK);
            }
        }

        if (state.disconnecting)
        {
            const DWORD elapsed = (DWORD)(GetTickCount() - state.disconnect_started);
            if ((unsigned long)elapsed >= w5100_retry_timeout_ms())
            {
                close_socket_handle(socket);
                sn[SN_SR] = SN_SR_CLOSED;
                set_socket_interrupt(socket, SN_IR_TIMEOUT);
                return;
            }
        }

        if (sn[SN_SR] == SN_SR_ESTABLISHED || sn[SN_SR] == SN_SR_FIN_WAIT ||
            sn[SN_SR] == SN_SR_UDP)
        {
            unsigned char packet[2048];
            if (sn[SN_SR] == SN_SR_UDP)
            {
                sockaddr_in from;
                int from_length = sizeof(from);
                int received = recvfrom(state.handle, (char*)packet + 8,
                    sizeof(packet) - 8, 0, (sockaddr*)&from, &from_length);
                if (received >= 0 && state.rx_size + (unsigned)received + 8 <= W5100_SOCKET_BUFFER_SIZE)
                {
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u UDP RX %d bytes from %u.%u.%u.%u:%u\n",
                        socket, received,
                        ((unsigned char*)&from.sin_addr.s_addr)[0],
                        ((unsigned char*)&from.sin_addr.s_addr)[1],
                        ((unsigned char*)&from.sin_addr.s_addr)[2],
                        ((unsigned char*)&from.sin_addr.s_addr)[3],
                        (unsigned)ntohs(from.sin_port));
                    if (ntohs(from.sin_port) == 16384 && received >= 4)
                    {
                        const unsigned char* tnfs = packet + 8;
                        spectranet_debug_printf(
                            "Spectranet: TNFS RX SID=%04X SEQ=%02X OP=%02X ERR=%02X LEN=%d\n",
                            (unsigned)(tnfs[0] | (tnfs[1] << 8)),
                            tnfs[2], tnfs[3], received >= 5 ? tnfs[4] : 0,
                            received);
                        // Trace guest firmware after a TNFS response arrives.
                        // The startup trace ends before the MOUNT reply is processed.
                        g_tnfs_trace_active = true;
                        g_tnfs_trace_count = 0;
                        g_tnfs_io_trace_active = true;
                        g_tnfs_io_trace_count = 0;
                        spectranet_debug_printf(
                            "Spectranet: TNFS response received; tracing next 256 M1 fetches\n");
                        const unsigned dump_length = received < 64 ?
                            (unsigned)received : 64U;
                        char dump[64 * 3 + 1];
                        unsigned dump_pos = 0;
                        for (unsigned i = 0; i < dump_length; ++i)
                        {
                            dump[dump_pos++] = "0123456789ABCDEF"[tnfs[i] >> 4];
                            dump[dump_pos++] = "0123456789ABCDEF"[tnfs[i] & 0x0F];
                            if (i + 1 < dump_length)
                                dump[dump_pos++] = ' ';
                        }
                        dump[dump_pos] = 0;
                        spectranet_debug_printf(
                            "Spectranet: TNFS RX DATA (%u/%d): %s%s\n",
                            dump_length, received, dump,
                            dump_length < (unsigned)received ? " ..." : "");
                    }
                    unsigned char header[8];
                    memcpy(header, &from.sin_addr.s_addr, 4);
                    write_be16(header + 4, ntohs(from.sin_port));
                    write_be16(header + 6, (unsigned short)received);
                    const unsigned base = rx_buffer_base(socket);
                    ring_copy_in(base, state.rx_write, header, 8);
                    state.rx_write = (unsigned short)(state.rx_write + 8);
                    ring_copy_in(base, state.rx_write, packet + 8, (unsigned)received);
                    state.rx_write = (unsigned short)(state.rx_write + received);
                    state.rx_size = (unsigned short)(state.rx_size + received + 8);
                    update_rx_size(socket);
                    if (ntohs(from.sin_port) == 16384)
                    {
                        spectranet_debug_printf(
                            "Spectranet: W5100 S%u UDP RX queued pseudoheader=8 "
                            "payload=%d rx_write=%04X rx_size=%u RX_RSR=%u\n",
                            socket, received, state.rx_write, state.rx_size,
                            read_be16(sn + SN_RX_RSR0));
                    }
                    set_socket_interrupt(socket, SN_IR_RECV);
                }
                else if (received == SOCKET_ERROR)
                {
                    const int error = WSAGetLastError();
                    if (error != WSAEWOULDBLOCK)
                        spectranet_debug_printf(
                            "Spectranet: W5100 S%u UDP recvfrom failed (WSA %d)\n",
                            socket, error);
                }
            }
            else if (state.rx_size < W5100_SOCKET_BUFFER_SIZE)
            {
                unsigned received_total = 0;
                bool peer_closed = false;
                bool receive_failed = false;
                int receive_error = 0;

                // Drain all data currently available from Winsock. TCP is a
                // byte stream: one recv() is not guaranteed to return a whole
                // guest-visible message, and FIN may follow the final payload
                // in the same service interval.
                while (state.rx_size < W5100_SOCKET_BUFFER_SIZE)
                {
                    const unsigned available =
                        W5100_SOCKET_BUFFER_SIZE - state.rx_size;
                    const unsigned contiguous = W5100_SOCKET_BUFFER_SIZE -
                        (state.rx_write & 0x07FF);
                    const unsigned request = available < contiguous ?
                        available : contiguous;
                    if (!request)
                        break;

                    const int received = recv(state.handle, (char*)packet,
                        request > sizeof(packet) ? sizeof(packet) : request, 0);
                    if (received > 0)
                    {
                        ring_copy_in(rx_buffer_base(socket), state.rx_write,
                            packet, (unsigned)received);
                        state.rx_write = (unsigned short)(
                            state.rx_write + received);
                        state.rx_size = (unsigned short)(
                            state.rx_size + received);
                        received_total += (unsigned)received;
                        continue;
                    }

                    if (received == 0)
                    {
                        peer_closed = true;
                        break;
                    }

                    receive_error = WSAGetLastError();
                    if (receive_error != WSAEWOULDBLOCK)
                        receive_failed = true;
                    break;
                }

                if (received_total)
                {
                    update_rx_size(socket);
                    set_socket_interrupt(socket, SN_IR_RECV);
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u TCP RX %u bytes (buffer=%u)\n",
                        socket, received_total, state.rx_size);
                }

                if (peer_closed)
                {
                    if (state.disconnecting)
                    {
                        close_socket_handle(socket);
                        sn[SN_SR] = SN_SR_CLOSED;
                    }
                    else
                        sn[SN_SR] = SN_SR_CLOSE_WAIT;
                    set_socket_interrupt(socket, SN_IR_DISCON);
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u TCP peer sent FIN (buffer=%u)\n",
                        socket, state.rx_size);
                    if (state.handle == INVALID_SOCKET)
                        return;
                }
                else if (receive_failed)
                {
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u TCP recv failed (WSA %d)\n",
                        socket, receive_error);
                    close_socket_handle(socket);
                    sn[SN_SR] = SN_SR_CLOSED;
                    set_socket_interrupt(socket, state.disconnecting ?
                        SN_IR_TIMEOUT : SN_IR_DISCON);
                    return;
                }
            }
        }

        if (state.send_pending && state.handle != INVALID_SOCKET)
        {
            const unsigned short rd = read_be16(sn + SN_TX_RD0);
            const unsigned base = tx_buffer_base(socket);
            const unsigned contiguous = W5100_SOCKET_BUFFER_SIZE - (rd & 0x07FF);
            const unsigned request = state.send_remaining < contiguous ?
                state.send_remaining : contiguous;

            if (sn[SN_SR] == SN_SR_UDP)
            {
                unsigned char packet[W5100_SOCKET_BUFFER_SIZE];
                ring_copy_out(base, rd, packet, state.send_remaining);
                sockaddr_in remote;
                memset(&remote, 0, sizeof(remote));
                remote.sin_family = AF_INET;
                memcpy(&remote.sin_addr.s_addr, sn + SN_DIPR0, 4);
                remote.sin_port = htons(read_be16(sn + SN_DPORT0));
                int sent = sendto(state.handle, (const char*)packet,
                    state.send_remaining, 0, (sockaddr*)&remote, sizeof(remote));
                if (sent == state.send_remaining)
                {
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u UDP TX %d bytes to %u.%u.%u.%u:%u\n",
                        socket, sent,
                        ((unsigned char*)&remote.sin_addr.s_addr)[0],
                        ((unsigned char*)&remote.sin_addr.s_addr)[1],
                        ((unsigned char*)&remote.sin_addr.s_addr)[2],
                        ((unsigned char*)&remote.sin_addr.s_addr)[3],
                        (unsigned)ntohs(remote.sin_port));
                    if (ntohs(remote.sin_port) == 16384 && sent >= 4)
                    {
                        spectranet_debug_printf(
                            "Spectranet: TNFS TX SID=%04X SEQ=%02X OP=%02X LEN=%d\n",
                            (unsigned)(packet[0] | (packet[1] << 8)),
                            packet[2], packet[3], sent);
                        const unsigned tx_dump_length = sent < 32 ? (unsigned)sent : 32U;
                        char tx_dump[32 * 3 + 1];
                        unsigned tx_dump_pos = 0;
                        for (unsigned i = 0; i < tx_dump_length; ++i)
                        {
                            tx_dump[tx_dump_pos++] = "0123456789ABCDEF"[packet[i] >> 4];
                            tx_dump[tx_dump_pos++] = "0123456789ABCDEF"[packet[i] & 0x0F];
                            if (i + 1 < tx_dump_length) tx_dump[tx_dump_pos++] = ' ';
                        }
                        tx_dump[tx_dump_pos] = 0;
                        spectranet_debug_printf("Spectranet: TNFS TX DATA (%u/%d): %s\n", tx_dump_length, sent, tx_dump);
                    }
                    write_be16(sn + SN_TX_RD0, (unsigned short)(rd + sent));
                    state.send_remaining = 0;
                    state.send_pending = false;
                    set_socket_interrupt(socket, SN_IR_SEND_OK);
                }
                else if (sent == SOCKET_ERROR && WSAGetLastError() != WSAEWOULDBLOCK)
                {
                    const int error = WSAGetLastError();
                    spectranet_debug_printf(
                        "Spectranet: W5100 S%u UDP sendto failed (WSA %d)\n",
                        socket, error);
                    state.send_pending = false;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            else
            {
                unsigned char packet[W5100_SOCKET_BUFFER_SIZE];
                ring_copy_out(base, rd, packet, request);
                int sent = send(state.handle, (const char*)packet, request, 0);
                if (sent > 0)
                {
                    write_be16(sn + SN_TX_RD0, (unsigned short)(rd + sent));
                    state.send_remaining = (unsigned short)(state.send_remaining - sent);
                    if (!state.send_remaining)
                    {
                        state.send_pending = false;
                        set_socket_interrupt(socket, SN_IR_SEND_OK);
                    }
                }
                else if (sent == SOCKET_ERROR && WSAGetLastError() != WSAEWOULDBLOCK)
                {
                    state.send_pending = false;
                    set_socket_interrupt(socket, SN_IR_TIMEOUT);
                }
            }
            update_tx_free(socket);
        }
    }

    static unsigned char w5100_read(unsigned offset)
    {
        if (offset >= W5100_REGISTER_SIZE)
            return 0xFF;

        if (offset < W5100_SOCKET_BASE)
        {
            unsigned char value = g_w5100_registers[offset];
            if (offset >= 0x0001 && offset <= 0x0004)
            {
                if (g_host_gateway_valid)
                    value = g_host_gateway[offset - 1];
                spectranet_debug_printf(
                    "Spectranet: W5100 GAR[%u] read = %02X\n",
                    offset - 1, value);
            }
            return value;
        }

        const unsigned relative = offset - W5100_SOCKET_BASE;
        const unsigned socket = relative / W5100_SOCKET_STRIDE;
        const unsigned reg = relative % W5100_SOCKET_STRIDE;
        if (socket >= W5100_SOCKET_COUNT || reg >= W5100_SOCKET_REG_SIZE)
            return 0x00;

        // W5100 reserves 0x17-0x1F and 0x2C-0x2F.
        // 0x2A-0x2B is the read-only Sn_RX_WR pointer.
        if ((reg >= 0x17 && reg <= 0x1F) ||
            (reg >= 0x2C && reg <= 0x2F))
            return 0x00;

        if (reg == SN_TX_FSR0 || reg == SN_TX_FSR0 + 1)
            update_tx_free(socket);
        const unsigned char read_value = socket_registers(socket)[reg];
        if (g_tnfs_io_trace_active && g_tnfs_io_trace_count < 256)
        {
            ++g_tnfs_io_trace_count;
            spectranet_debug_printf("Spectranet: TNFS W5100 READ #%03u OFF=%04X S%u REG=%02X VALUE=%02X\n", g_tnfs_io_trace_count, offset, socket, reg, read_value);
            if (g_tnfs_io_trace_count == 256) g_tnfs_io_trace_active = false;
        }
        return read_value;
    }

    static void w5100_write(unsigned offset, unsigned char value)
    {
        if (offset >= W5100_REGISTER_SIZE)
            return;

        if (offset < W5100_SOCKET_BASE)
        {
            // GAR is host-managed in this network-adapter mode. Ignore the
            // guest firmware's unconfigured/static gateway writes so reads
            // continue to expose the active host default gateway.
            if (offset >= 0x0001 && offset <= 0x0004)
            {
                spectranet_debug_printf(
                    "Spectranet: ignored guest GAR[%u] write %02X (host gateway)\n",
                    offset - 1, value);
                return;
            }

            if (offset == W5100_MR)
            {
                if (value & 0x80)
                    w5100_reset();
                else
                    g_w5100_registers[offset] = (unsigned char)(value & 0x7F);
                return;
            }

            // VERSIONR is read-only on the W5100.
            if (offset == 0x0022)
                return;

            if (offset == W5100_IR)
            {
                // Global non-socket causes are write-one-to-clear. Socket
                // summary bits are derived from Sn_IR and reassert as needed.
                g_w5100_registers[offset] &= (unsigned char)~(value & 0xF0);
                update_common_interrupts();
                return;
            }

            if (offset == W5100_IMR)
            {
                // Bit 4 is reserved. Re-evaluate the physical /INT line
                // immediately when the common interrupt mask changes.
                g_w5100_registers[offset] = (unsigned char)(value & 0xEF);
                update_common_interrupts();
                return;
            }

            if (offset == W5100_RTR0 || offset == W5100_RTR0 + 1 ||
                offset == W5100_RCR)
            {
                g_w5100_registers[offset] = value;
                return;
            }

            g_w5100_registers[offset] = value;
            return;
        }

        const unsigned relative = offset - W5100_SOCKET_BASE;
        const unsigned socket = relative / W5100_SOCKET_STRIDE;
        const unsigned reg = relative % W5100_SOCKET_STRIDE;
        if (socket >= W5100_SOCKET_COUNT || reg >= W5100_SOCKET_REG_SIZE)
            return;

        unsigned char* sn = socket_registers(socket);
        if (g_tnfs_io_trace_active && g_tnfs_io_trace_count < 256)
        {
            ++g_tnfs_io_trace_count;
            spectranet_debug_printf("Spectranet: TNFS W5100 WRITE #%03u OFF=%04X S%u REG=%02X VALUE=%02X\n", g_tnfs_io_trace_count, offset, socket, reg, value);
            if (g_tnfs_io_trace_count == 256) g_tnfs_io_trace_active = false;
        }
        if (reg == SN_CR)
        {
            sn[SN_CR] = value;
            w5100_socket_command(socket, value);
            return;
        }

        if (reg == SN_IR)
        {
            sn[SN_IR] &= (unsigned char)~value;
            update_common_interrupts();
            return;
        }

        if ((reg >= 0x17 && reg <= 0x1F) ||
            (reg >= 0x2C && reg <= 0x2F) ||
            (reg >= SN_RX_WR0 && reg <= SN_RX_WR0 + 1) ||
            reg == SN_SR ||
            reg == SN_TX_FSR0 || reg == SN_TX_FSR0 + 1 ||
            reg == SN_TX_RD0 || reg == SN_TX_RD0 + 1 ||
            reg == SN_RX_RSR0 || reg == SN_RX_RSR0 + 1)
            return;

        if (reg >= SN_DIPR0 && reg < SN_DIPR0 + 4)
        {
            spectranet_debug_printf(
                "Spectranet: W5100 S%u DIPR[%u] <= %02X\n",
                socket, reg - SN_DIPR0, value);
        }
        sn[reg] = value;
    }

    static unsigned char flash_manufacturer_id()
    {
        return g_flash_chip == FLASH_CHIP_SST_39SF010A ? 0xBF : 0x01;
    }

    static unsigned char flash_device_id()
    {
        return g_flash_chip == FLASH_CHIP_SST_39SF010A ? 0xB5 : 0x20;
    }

    static void flash_reset_command()
    {
        g_flash_command = FLASH_CMD_IDLE;
        g_flash_id_mode = false;
    }

    static void flash_erase(unsigned address)
    {
        const unsigned sector_size = g_flash_chip == FLASH_CHIP_SST_39SF010A ?
            0x1000 : 0x4000;
        const unsigned first = address & ~(sector_size - 1);
        if (first < sizeof(g_flash))
        {
            unsigned count = sector_size;
            if (first + count > sizeof(g_flash))
                count = (unsigned)sizeof(g_flash) - first;
            memset(g_flash + first, 0xFF, count);
            g_flash_dirty = true;
        }
    }

    static void flash_write(unsigned address, unsigned char value)
    {
        if (value == 0xF0 && g_flash_command != FLASH_CMD_PROGRAM)
        {
            flash_reset_command();
            return;
        }

        switch (g_flash_command)
        {
        case FLASH_CMD_IDLE:
            if (address == 0x5555 && value == 0xAA)
                g_flash_command = FLASH_CMD_UNLOCK1;
            break;

        case FLASH_CMD_UNLOCK1:
            g_flash_command = (address == 0x2AAA && value == 0x55) ?
                FLASH_CMD_UNLOCK2 : FLASH_CMD_IDLE;
            break;

        case FLASH_CMD_UNLOCK2:
            g_flash_command = FLASH_CMD_IDLE;
            if (address == 0x5555 && value == 0x90)
                g_flash_id_mode = true;
            else if (address == 0x5555 && value == 0xA0)
                g_flash_command = FLASH_CMD_PROGRAM;
            else if (address == 0x5555 && value == 0x80)
                g_flash_command = FLASH_CMD_ERASE_UNLOCK1;
            break;

        case FLASH_CMD_PROGRAM:
            if (address < sizeof(g_flash))
            {
                // NOR Flash programming can only change a bit from 1 to 0.
                g_flash[address] &= value;
                g_flash_dirty = true;
            }
            g_flash_command = FLASH_CMD_IDLE;
            break;

        case FLASH_CMD_ERASE_UNLOCK1:
            g_flash_command = (address == 0x5555 && value == 0xAA) ?
                FLASH_CMD_ERASE_UNLOCK2 : FLASH_CMD_IDLE;
            break;

        case FLASH_CMD_ERASE_UNLOCK2:
            g_flash_command = (address == 0x2AAA && value == 0x55) ?
                FLASH_CMD_ERASE_CONFIRM : FLASH_CMD_IDLE;
            break;

        case FLASH_CMD_ERASE_CONFIRM:
            if (value == 0x30)
                flash_erase(address);
            else if (address == 0x5555 && value == 0x10)
            {
                memset(g_flash, 0xFF, sizeof(g_flash));
                g_flash_dirty = true;
            }
            g_flash_command = FLASH_CMD_IDLE;
            break;
        }
    }

    static bool read_physical_page(unsigned char page, unsigned offset,
        unsigned char& value)
    {
        offset &= PAGE_SIZE - 1;

        if (page < FLASH_PAGE_COUNT)
        {
            const unsigned address = (unsigned)page * PAGE_SIZE + offset;
            if (g_flash_id_mode)
            {
                if (address == 0) value = flash_manufacturer_id();
                else if (address == 1) value = flash_device_id();
                else value = 0xFF;
            }
            else
                value = g_flash[address];
            return true;
        }

        if (page == 0x40)
        {
            if (!g_network_enabled)
            {
                value = 0xFF;
                return true;
            }
            value = w5100_read(offset);
            return true;
        }

        if (page >= W5100_BUFFER_PAGE_FIRST && page <= W5100_BUFFER_PAGE_LAST)
        {
            if (!g_network_enabled)
            {
                value = 0xFF;
                return true;
            }
            value = g_w5100_buffers[
                (unsigned)(page - W5100_BUFFER_PAGE_FIRST) * PAGE_SIZE + offset];
            return true;
        }

        if (page >= 0xC0 && page <= 0xDF)
        {
            value = g_sram[(unsigned)(page - 0xC0) * PAGE_SIZE + offset];
            return true;
        }

        value = 0xFF;
        return true;
    }

    static bool write_physical_page(unsigned char page, unsigned offset,
        unsigned char value)
    {
        offset &= PAGE_SIZE - 1;

        if (page < FLASH_PAGE_COUNT)
        {
            flash_write((unsigned)page * PAGE_SIZE + offset, value);
            return true;
        }

        if (page == 0x40)
        {
            if (g_network_enabled)
                w5100_write(offset, value);
            return true;
        }

        if (page >= W5100_BUFFER_PAGE_FIRST && page <= W5100_BUFFER_PAGE_LAST)
        {
            if (g_network_enabled)
                g_w5100_buffers[
                (unsigned)(page - W5100_BUFFER_PAGE_FIRST) * PAGE_SIZE + offset] = value;
            return true;
        }

        if (page >= 0xC0 && page <= 0xDF)
        {
            const unsigned sram_address =
                (unsigned)(page - 0xC0) * PAGE_SIZE + offset;
            g_sram[sram_address] = value;
            // Trace writes to the Spectranet BASIC-extension workspace. This
            // distinguishes a ROM-side save from an incorrect memory mapping.
            if (page == 0xC0 && offset >= 0xF90 && offset <= 0xF96)
            {
                static unsigned sysvar_write_count = 0;
                if (sysvar_write_count < 64)
                {
                    ++sysvar_write_count;
                    spectranet_debug_printf(
                        "[SPECTRANET] SRAM-SYSVAR-WRITE #%02u PC=%04X "
                        "ADDR=%04X VALUE=%02X PAGEB=%02X CTRL=%02X\\n",
                        sysvar_write_count, GetPC(), 0x3000 + offset,
                        value, g_page_b, g_control);
                }
            }
            return true;
        }

        return true;
    }

    static unsigned char page_for_address(unsigned address)
    {
        if (address < 0x1000) return 0x00;
        if (address < 0x2000) return g_page_a;
        if (address < 0x3000) return g_page_b;
        return 0xC0;
    }

    // One concise record for every actual Spectranet ROM/RAM mapping change.
    static void log_memory_map(const char* reason, unsigned pc)
    {
        spectranet_debug_printf(
            "[SPECTRANET] ROM-MAP reason=%s PC=%04X PAGEIN=%u A=%02X B=%02X "
            "0000-0FFF=FLASH:00 1000-1FFF=%s:%02X 2000-2FFF=%s:%02X "
            "3000-3FFF=SRAM:C0\r\n",
            reason, pc & 0xFFFF, (g_control & 0x01) ? 1U : 0U,
            g_page_a, g_page_b,
            (g_page_a <= 0x1F) ? "FLASH" : (g_page_a >= 0xC0 && g_page_a <= 0xDF) ? "SRAM" : "UNMAPPED",
            g_page_a,
            (g_page_b <= 0x1F) ? "FLASH" : (g_page_b >= 0xC0 && g_page_b <= 0xDF) ? "SRAM" : "UNMAPPED",
            g_page_b);
    }
}

void spectranet_init(const char* ini_path)
{
    initialize_socket_handles();
    g_enabled = false;
    g_page_a = 0;
    g_page_b = 0;
    g_control = 0;
    g_trap_address = 0;
    g_trap_low_pending = false;
    g_trap_valid = false;
    g_trap_fired = false;
    g_trap_in_nmi = false;
    g_trap_skip_once = false;
    g_exec_status_clear_pending = false;
    g_pagein_pending = false;
    g_pageout_pending = false;
    g_tnfs_init_logged = false;
    g_tnfs_trace_active = false;
    g_tnfs_trace_count = 0;

    memset(g_flash, 0xFF, sizeof(g_flash));
    memset(g_sram, 0x00, sizeof(g_sram));
    g_flash_dirty = false;
    g_flash_chip = FLASH_CHIP_SST_39SF010A;
    flash_reset_command();
    w5100_reset();

    if (!ini_path || !ini_path[0])
        return;

    g_enabled = GetPrivateProfileIntA("SPECTRANET", "Enabled", 0, ini_path) != 0;
    if (!g_enabled)
        return;

    g_network_enabled = GetPrivateProfileIntA("SPECTRANET", "NetworkEnabled", 1,
        ini_path) != 0;

    char chip_name[64] = "SST39SF010A";
    GetPrivateProfileStringA("SPECTRANET", "FlashChip", "SST39SF010A",
        chip_name, sizeof(chip_name), ini_path);
    if (_stricmp(chip_name, "AM29F010") == 0 ||
        _stricmp(chip_name, "AMD29F010") == 0)
        g_flash_chip = FLASH_CHIP_AMD_29F010;
    else
        g_flash_chip = FLASH_CHIP_SST_39SF010A;

    GetPrivateProfileStringA("SPECTRANET", "FlashImage", "spectranet.rom",
        g_flash_image_path, sizeof(g_flash_image_path), ini_path);

    FILE* image = fopen(g_flash_image_path, "rb");
    if (image)
    {
        const size_t loaded = fread(g_flash, 1, sizeof(g_flash), image);
        fclose(image);
        spectranet_debug_printf("Spectranet: Flash image loaded (%u/%u bytes): %s\n",
            (unsigned)loaded, (unsigned)sizeof(g_flash), g_flash_image_path);
    }
    else
    {
        spectranet_debug_printf("Spectranet: Flash image not found: %s (Flash reads as FF)\n",
            g_flash_image_path);
    }
    spectranet_debug_printf("Spectranet: Flash model %s\n",
        g_flash_chip == FLASH_CHIP_SST_39SF010A ? "SST39SF010A (4 KiB sectors)" :
        "AM29F010 (16 KiB sectors)");

    if (g_network_enabled)
    {
        WSADATA data;
        const int wsa_result = WSAStartup(MAKEWORD(2, 2), &data);
        if (wsa_result != 0)
        {
            spectranet_debug_printf("Spectranet: WSAStartup failed (%d), network card disconnected\n",
                wsa_result);
            g_network_enabled = false;
        }
        else
        {
            g_winsock_started = true;
            spectranet_debug_printf("Spectranet: W5100 network card connected (Winsock 2.2)\n");
        }
    }
    else
        spectranet_debug_printf("Spectranet: W5100 network card disconnected by configuration\n");

    if (g_network_enabled && g_winsock_started)
    {
        // Refresh adapter data after Winsock is ready, then seed only a
        // completely erased network config block in the volatile Flash view.
        update_host_gateway();
        initialize_default_flash_network_config();
    }
}

void spectranet_reset()
{
    if (!g_enabled)
        return;

    g_page_a = 0;
    g_page_b = 0;
    g_control = 0x01;
    log_memory_map("RESET", 0);
    g_trap_address = 0;
    g_trap_low_pending = false;
    g_trap_valid = false;
    g_trap_fired = false;
    g_trap_in_nmi = false;
    g_trap_skip_once = false;
    g_exec_status_clear_pending = false;
    g_pagein_pending = false;
    g_pageout_pending = false;
    g_tnfs_init_logged = false;
    flash_reset_command();
    w5100_reset();
}

bool spectranet_m1_trap(unsigned address)
{
    if (!g_enabled)
        return false;

    address &= 0xFFFF;

    // Trace the two modules that install BASIC extensions. A missing BASEXT
    // initialization leaves commands such as %mount unregistered and causes
    // the Spectrum ROM to report "C Nonsense in BASIC".
    static bool config_init_logged = false;
    static bool basext_init_logged = false;
    static unsigned basicext_add_count = 0;
    static unsigned rst8_trace_count = 0;
    static bool rst8_follow_trace_active = false;
    static unsigned rst8_follow_trace_count = 0;

    if (!config_init_logged && (g_control & 0x01) &&
        g_page_b == 0x04 && address == 0x27F2)
    {
        config_init_logged = true;
        spectranet_debug_printf(
            "[SPECTRANET] CONFIG-INIT page=04 PC=27F2 entered\n");
    }
    if (!basext_init_logged && (g_control & 0x01) &&
        g_page_b == 0x05 && address == 0x251D)
    {
        basext_init_logged = true;
        spectranet_debug_printf(
            "[SPECTRANET] BASEXT-INIT page=05 PC=251D entered\n");
    }
    if ((g_control & 0x01) && address == 0x3E93 &&
        basicext_add_count < 32)
    {
        ++basicext_add_count;
        spectranet_debug_printf(
            "[SPECTRANET] BASICEXT-ADD #%02u pageB=%02X\n",
            basicext_add_count, g_page_b);
    }
    if (address == 0x0008 && rst8_trace_count < 16)
    {
        ++rst8_trace_count;
        rst8_follow_trace_active = true;
        rst8_follow_trace_count = 0;

        // Spectrum 48K/128K BASIC workspace:
        // ERR_NR at 5C3A and CH_ADD (current BASIC text pointer) at 5C5D.
        const unsigned char err_nr = Rm(0x5C3A);
        const unsigned char ch_lo = Rm(0x5C5D);
        const unsigned char ch_hi = Rm(0x5C5E);
        const unsigned ch_add = (unsigned)ch_lo | ((unsigned)ch_hi << 8);
        char text_bytes[48];
        unsigned text_pos = 0;
        for (unsigned i = 0; i < 12; ++i)
        {
            const unsigned char value = Rm((ch_add + i) & 0xFFFF);
            text_pos += (unsigned)snprintf(
                text_bytes + text_pos, sizeof(text_bytes) - text_pos,
                "%s%02X", i ? " " : "", value);
        }
        spectranet_debug_printf(
            "[SPECTRANET] RST8 #%02u A=%02X B=%02X CTRL=%02X ERR_NR=%02X CH_ADD=%04X TEXT=%s\n",
            rst8_trace_count, g_page_a, g_page_b, g_control,
            err_nr, ch_add, text_bytes);
    }
    else if (rst8_follow_trace_active && rst8_follow_trace_count < 96)
    {
        ++rst8_follow_trace_count;
        const unsigned char opcode = Rm(address);
        const unsigned char ch_lo = Rm(0x5C5D);
        const unsigned char ch_hi = Rm(0x5C5E);
        const unsigned ch_add = (unsigned)ch_lo | ((unsigned)ch_hi << 8);
        const unsigned char err_nr = Rm(0x5C3A);

        // 3000-3FFF is Spectranet's physical SRAM page C0 in this mapping.
        // Rm() reads the CPU's currently visible address space and is not a
        // reliable way to inspect this bank while the handler is paging ROM.
        const unsigned char saved_err = g_sram[0xF93];
        const unsigned saved_ch =
            (unsigned)g_sram[0xF94] | ((unsigned)g_sram[0xF95] << 8);
        const unsigned table_top =
            (unsigned)g_sram[0xF91] | ((unsigned)g_sram[0xF92] << 8);
        const unsigned char ch0 = Rm(ch_add);
        const unsigned char ch1 = Rm((ch_add + 1) & 0xFFFF);
        const unsigned char ch2 = Rm((ch_add + 2) & 0xFFFF);

        // Snapshot the registered command table directly from SRAM page C0.
        char table_dump[256];
        unsigned table_pos = 0;
        for (unsigned i = 0; i < 64 && table_pos + 4 < sizeof(table_dump); ++i)
        {
            const unsigned offset = 0xA00 + i * 4;
            if (offset + 3 >= sizeof(g_sram))
                break;
            table_pos += (unsigned)snprintf(table_dump + table_pos,
                sizeof(table_dump) - table_pos, "%s%02X %02X %02X %02X",
                i ? " | " : "", g_sram[offset], g_sram[offset + 1],
                g_sram[offset + 2], g_sram[offset + 3]);
            if (g_sram[offset] == 0x00 && g_sram[offset + 1] == 0x00 &&
                g_sram[offset + 2] == 0x00 && g_sram[offset + 3] == 0x00)
                break;
        }
        spectranet_debug_printf(
            "[SPECTRANET] RST8-M1 #%02u PC=%04X OP=%02X A=%02X B=%02X CTRL=%02X ERR=%02X SAVED_ERR=%02X CH=%04X[%02X %02X %02X] SAVED_CH=%04X TABLE_TOP=%04X\n",
            rst8_follow_trace_count, address, opcode,
            g_page_a, g_page_b, g_control, err_nr, saved_err,
            ch_add, ch0, ch1, ch2, saved_ch, table_top);
        if (rst8_follow_trace_count == 1)
            spectranet_debug_printf("[SPECTRANET] BASEXT-TABLE SRAM-C0: %s\n", table_dump);
        if (rst8_follow_trace_count == 96)
        {
            rst8_follow_trace_active = false;
            spectranet_debug_printf("[SPECTRANET] RST8-M1 trace complete\n");
        }
    }

    // R1002.1 F_initroms dispatches the TNFS module through page 03's
    // 2053h initialization vector. Log the actual guest instruction fetch,
    // rather than inferring initialization from the Flash image alone.
    if (!g_tnfs_init_logged && (g_control & 0x01) &&
        g_page_b == 0x03 && address == 0x2053)
    {
        g_tnfs_init_logged = true;
        g_tnfs_trace_active = true;
        g_tnfs_trace_count = 0;
        spectranet_debug_printf(
            "Spectranet: TNFS module init vector entered (Flash page 03, PC=2053)\n");
    }

    // Capture only the first 256 instruction fetches after TNFS init begins.
    if (g_tnfs_trace_active && g_tnfs_trace_count < 256)
    {
        ++g_tnfs_trace_count;
        spectranet_debug_printf(
            "Spectranet: TNFS M1 #%03u PC=%04X A=%02X B=%02X CTRL=%02X\n",
            g_tnfs_trace_count, address, g_page_a, g_page_b, g_control);
        if (g_tnfs_trace_count == 256)
        {
            g_tnfs_trace_active = false;
            spectranet_debug_printf("Spectranet: TNFS M1 trace complete\n");
        }
    }

    // EXECTRAP is a one-M1 status indication for the fixed page-out vector.
    if (g_exec_status_clear_pending)
    {
        g_control &= (unsigned char)~0x02;
        g_exec_status_clear_pending = false;
    }

    if (g_trap_in_nmi)
        return false;

    // The CPLD unpages at the end of the M1 cycle for address 007C.
    // Keep PAGEIN active until that opcode has actually been fetched.
    if ((g_control & 0x01) && address == 0x007C)
    {
        g_pageout_pending = true;
        return false;
    }

    // The fixed CALL trap only pages the ROM in. The opcode at the trapped
    // address (HLCALL/IXCALL or the page-in RET stub) must execute normally;
    // this is not a Z80 NMI and must not enter the programmable-trap handler.
    if (!(g_control & 0x01) && address >= 0x3FF8 && address <= 0x3FFF)
    {
        g_control |= 0x05; // PAGEIN + CALLTRAP status
        g_pagein_pending = true;
        log_memory_map("CALL-TRAP-PAGEIN", address);
        return false;
    }

    if (!(g_control & 0x08) || !g_trap_valid)
        return false;

    if (g_trap_skip_once && address == g_trap_address)
    {
        g_trap_skip_once = false;
        g_trap_fired = false;
        return false;
    }

    if (g_trap_fired || address != g_trap_address)
        return false;

    g_trap_fired = true;
    g_trap_in_nmi = true;
    g_control |= 0x02; // CPLD execution-trap status
    return true;
}

bool spectranet_take_pagein()
{
    const bool pending = g_pagein_pending;
    g_pagein_pending = false;
    return pending;
}

bool spectranet_take_pageout()
{
    if (!g_pageout_pending)
        return false;

    g_pageout_pending = false;
    g_control &= (unsigned char)~0x05; // PAGEIN + CALLTRAP
    g_control |= 0x02; // EXECTRAP status for the unpage M1 cycle
    g_exec_status_clear_pending = true;
    log_memory_map("PAGEOUT-TRAP", 0x007C);
    return true;
}

void spectranet_retn(unsigned return_address)
{
    if (!g_trap_in_nmi)
        return;

    g_trap_in_nmi = false;
    g_control &= (unsigned char)~0x02;
    if ((return_address & 0xFFFF) == g_trap_address)
        g_trap_skip_once = true;
    else
    {
        g_trap_fired = false;
        g_trap_skip_once = false;
    }
}

void spectranet_service()
{
    if (!g_enabled || !g_network_enabled || !g_winsock_started)
        return;
    for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
        w5100_service_socket(i);
}

void spectranet_done()
{
    if (g_flash_dirty && g_flash_image_path[0])
    {
        FILE* image = fopen(g_flash_image_path, "wb");
        if (image)
        {
            const size_t written = fwrite(g_flash, 1, sizeof(g_flash), image);
            fclose(image);
            if (written == sizeof(g_flash))
            {
                g_flash_dirty = false;
                spectranet_debug_printf("Spectranet: Flash image saved (%u bytes): %s\n",
                    (unsigned)written, g_flash_image_path);
            }
            else
                spectranet_debug_printf("Spectranet: Flash image save incomplete (%u/%u bytes): %s\n",
                    (unsigned)written, (unsigned)sizeof(g_flash), g_flash_image_path);
        }
        else
            spectranet_debug_printf("Spectranet: cannot save Flash image: %s\n", g_flash_image_path);
    }

    if (g_socket_handles_initialized && g_winsock_started)
    {
        for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
            close_socket_handle(i);
    }
    if (g_winsock_started)
    {
        WSACleanup();
        g_winsock_started = false;
    }
}

bool spectranet_is_enabled()
{
    return g_enabled;
}

bool spectranet_irq_pending()
{
    // Classic Spectranet routes the W5100 /INT pin through CPLD logic.
    // The optional maskable-interrupt trap at 0x0038 was removed from the
    // final design; normal firmware polls the W5100 registers instead.
    // Keep tracking the W5100 pin internally for diagnostics, but do not
    // wire it directly to the Z80 INT input.
    return false;
}

bool spectranet_mem_read(unsigned address, unsigned char& value)
{
    address &= 0xFFFF;
    if (!g_enabled || !(g_control & 0x01) || address >= 0x4000)
        return false;

    return read_physical_page(page_for_address(address),
        address & (PAGE_SIZE - 1), value);
}

bool spectranet_mem_write(unsigned address, unsigned char value)
{
    address &= 0xFFFF;
    if (!g_enabled || !(g_control & 0x01) || address >= 0x4000)
        return false;

    return write_physical_page(page_for_address(address),
        address & (PAGE_SIZE - 1), value);
}

bool spectranet_port_read(unsigned port, unsigned char& value)
{
    if (!g_enabled)
        return false;

    // CPLD decodes A0-A7 and A8-A9. For IN (n),A the previous A value
    // supplies A8-A9; callers needing a fixed select should use IN A,(C).
    port &= 0x03FF;
    if (port == 0x033B)
    {
        value = g_control;
        return true;
    }

    if (port == 0x023B)
    {
        // A read of TRAPSET resets the CPLD's low/high-byte write toggle.
        g_trap_low_pending = false;
        value = 0xFF;
        return true;
    }

    return false;
}

bool spectranet_port_write(unsigned port, unsigned char value)
{
    if (!g_enabled)
        return false;

    // Ignore A15-A11 and A10; preserve A8-A9 register selection and A0-A7.
    port &= 0x03FF;
    switch (port)
    {
    case 0x003B:
        if (g_page_a != value)
        {
            const unsigned char old_page = g_page_a;
            g_page_a = value;
            spectranet_debug_printf(
                "[SPECTRANET] ROM-PAGE-A PC=unknown %02X->%02X\r\n",
                old_page, g_page_a);
            log_memory_map("PAGE-A", 0);
        }
        return true;
    case 0x013B:
        if (g_page_b != value)
        {
            const unsigned char old_page = g_page_b;
            g_page_b = value;
            spectranet_debug_printf(
                "[SPECTRANET] ROM-PAGE-B PC=unknown %02X->%02X\r\n",
                old_page, g_page_b);
            log_memory_map("PAGE-B", 0);
        }
        return true;
    case 0x023B:
        if (!g_trap_low_pending)
        {
            g_trap_address = (unsigned short)((g_trap_address & 0xFF00) | value);
            g_trap_low_pending = true;
        }
        else
        {
            g_trap_address = (unsigned short)((g_trap_address & 0x00FF) |
                ((unsigned short)value << 8));
            g_trap_low_pending = false;
            g_trap_valid = true;
            g_trap_fired = false;
        }
        return true;
    case 0x033B:
    {
        const unsigned char old_control = g_control;
        g_control = (unsigned char)((g_control & (unsigned char)~0x09) |
            (value & 0x09));
        if ((old_control ^ g_control) & 0x01)
            log_memory_map((g_control & 0x01) ? "CONTROL-PAGEIN" : "CONTROL-PAGEOUT", 0);
        if ((old_control ^ g_control) & 0x08)
            spectranet_debug_printf("[SPECTRANET] PROGTRAP_EN=%u\r\n",
                (g_control & 0x08) ? 1U : 0U);
        return true;
    }
    default:
        return false;
    }
}
