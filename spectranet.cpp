#include "std.h"

#include "spectranet.h"

#include <stdio.h>
#include <string.h>

// Spectranet physical memory:
//   00-1F: 128 KiB Flash
//   40:    W5100 register aperture
//   44-47: W5100 TX/RX buffer RAM
//   C0-DF: 128 KiB SRAM
namespace
{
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

        W5100_MR = 0x0000,
        W5100_IR = 0x0015,
        W5100_IMR = 0x0016,
        W5100_RMSR = 0x001A,
        W5100_TMSR = 0x001B,

        SN_MR = 0x00,
        SN_CR = 0x01,
        SN_IR = 0x02,
        SN_SR = 0x03,
        SN_TX_FSR0 = 0x20,
        SN_TX_RD0 = 0x22,
        SN_TX_WR0 = 0x24,
        SN_RX_RSR0 = 0x26,
        SN_RX_RD0 = 0x28,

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
        SN_SR_UDP = 0x22,
        SN_SR_IPRAW = 0x32,
        SN_SR_MACRAW = 0x42
    };

    static bool g_enabled = false;
    static unsigned char g_page_a = 0;
    static unsigned char g_page_b = 0;
    static unsigned char g_control = 0;
    static unsigned short g_trap_address = 0;
    static bool g_trap_low_pending = false;

    static unsigned char g_flash[FLASH_PAGE_COUNT * PAGE_SIZE];
    static unsigned char g_sram[SRAM_PAGE_COUNT * PAGE_SIZE];
    static unsigned char g_w5100_registers[W5100_REGISTER_SIZE];
    static unsigned char g_w5100_buffers[4 * PAGE_SIZE];

    static unsigned short read_be16(const unsigned char* p)
    {
        return (unsigned short)(((unsigned short)p[0] << 8) | p[1]);
    }

    static void write_be16(unsigned char* p, unsigned short value)
    {
        p[0] = (unsigned char)(value >> 8);
        p[1] = (unsigned char)value;
    }

    static unsigned char* socket_registers(unsigned socket)
    {
        return g_w5100_registers + W5100_SOCKET_BASE +
            socket * W5100_SOCKET_STRIDE;
    }

    static void w5100_reset()
    {
        memset(g_w5100_registers, 0, sizeof(g_w5100_registers));
        memset(g_w5100_buffers, 0, sizeof(g_w5100_buffers));

        for (unsigned i = 0; i < W5100_SOCKET_COUNT; ++i)
        {
            unsigned char* sn = socket_registers(i);
            sn[SN_SR] = SN_SR_CLOSED;
            write_be16(sn + SN_TX_FSR0, 0x0800);
        }

        // W5100 default memory allocation: 2 KiB TX + 2 KiB RX per socket.
        g_w5100_registers[W5100_RMSR] = 0x55;
        g_w5100_registers[W5100_TMSR] = 0x55;
    }

    static void w5100_socket_command(unsigned socket, unsigned char command)
    {
        unsigned char* sn = socket_registers(socket);
        const unsigned char mode = sn[SN_MR] & 0x0F;

        switch (command)
        {
        case SN_CR_OPEN:
            sn[SN_IR] = 0;
            if (mode == 0x01) sn[SN_SR] = SN_SR_INIT;
            else if (mode == 0x02) sn[SN_SR] = SN_SR_UDP;
            else if (mode == 0x03) sn[SN_SR] = SN_SR_IPRAW;
            else if (mode == 0x04) sn[SN_SR] = SN_SR_MACRAW;
            else sn[SN_SR] = SN_SR_CLOSED;
            break;

        case SN_CR_LISTEN:
            if (sn[SN_SR] == SN_SR_INIT)
                sn[SN_SR] = SN_SR_LISTEN;
            break;

        case SN_CR_CONNECT:
            if (sn[SN_SR] == SN_SR_INIT)
                sn[SN_SR] = SN_SR_SYNSENT;
            break;

        case SN_CR_DISCON:
            if (sn[SN_SR] != SN_SR_CLOSED)
            {
                sn[SN_SR] = SN_SR_CLOSED;
                sn[SN_IR] |= SN_IR_DISCON;
            }
            break;

        case SN_CR_CLOSE:
            sn[SN_SR] = SN_SR_CLOSED;
            sn[SN_IR] = 0;
            write_be16(sn + SN_TX_FSR0, 0x0800);
            write_be16(sn + SN_TX_RD0, 0);
            write_be16(sn + SN_TX_WR0, 0);
            write_be16(sn + SN_RX_RSR0, 0);
            write_be16(sn + SN_RX_RD0, 0);
            break;

        case SN_CR_SEND:
        case SN_CR_SEND_MAC:
        case SN_CR_SEND_KEEP:
            // The command is accepted. Winsock transport will complete it
            // in the network-service layer added after this register model.
            break;

        case SN_CR_RECV:
            // RX buffer consumption is accounted for by the network layer.
            break;

        default:
            break;
        }

        // W5100 command register is self-clearing.
        sn[SN_CR] = 0;
    }

    static unsigned char w5100_read(unsigned offset)
    {
        if (offset >= W5100_REGISTER_SIZE)
            return 0xFF;

        if (offset < W5100_SOCKET_BASE)
            return g_w5100_registers[offset];

        const unsigned relative = offset - W5100_SOCKET_BASE;
        const unsigned socket = relative / W5100_SOCKET_STRIDE;
        const unsigned reg = relative % W5100_SOCKET_STRIDE;
        if (socket >= W5100_SOCKET_COUNT || reg >= W5100_SOCKET_REG_SIZE)
            return 0x00;

        unsigned char* sn = socket_registers(socket);
        if (reg == SN_TX_FSR0 || reg == SN_TX_FSR0 + 1)
        {
            // Fixed 2 KiB TX buffer allocation per socket for now.
            const unsigned short used = (unsigned short)(
                read_be16(sn + SN_TX_WR0) - read_be16(sn + SN_TX_RD0));
            const unsigned short free_size = used >= 0x0800 ? 0 :
                (unsigned short)(0x0800 - used);
            write_be16(sn + SN_TX_FSR0, free_size);
        }
        return sn[reg];
    }

    static void w5100_write(unsigned offset, unsigned char value)
    {
        if (offset >= W5100_REGISTER_SIZE)
            return;

        if (offset < W5100_SOCKET_BASE)
        {
            if (offset == W5100_MR)
            {
                if (value & 0x80)
                    w5100_reset();
                else
                    g_w5100_registers[offset] = (unsigned char)(value & 0x7F);
                return;
            }

            // Interrupt status bits are cleared by writing a one.
            if (offset == W5100_IR)
            {
                g_w5100_registers[offset] &= (unsigned char)~value;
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
        if (reg == SN_CR)
        {
            sn[SN_CR] = value;
            w5100_socket_command(socket, value);
            return;
        }

        if (reg == SN_IR)
        {
            sn[SN_IR] &= (unsigned char)~value;
            return;
        }

        // Socket status and receive-size registers are read-only.
        if (reg == SN_SR || reg == SN_RX_RSR0 || reg == SN_RX_RSR0 + 1)
            return;

        sn[reg] = value;
    }

    static bool read_physical_page(unsigned char page, unsigned offset,
        unsigned char& value)
    {
        offset &= PAGE_SIZE - 1;

        if (page < FLASH_PAGE_COUNT)
        {
            value = g_flash[(unsigned)page * PAGE_SIZE + offset];
            return true;
        }

        if (page == 0x40)
        {
            value = w5100_read(offset);
            return true;
        }

        if (page >= W5100_BUFFER_PAGE_FIRST &&
            page <= W5100_BUFFER_PAGE_LAST)
        {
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

        // Flash programming/erase command sequences are not implemented yet.
        if (page < FLASH_PAGE_COUNT)
            return true;

        if (page == 0x40)
        {
            w5100_write(offset, value);
            return true;
        }

        if (page >= W5100_BUFFER_PAGE_FIRST &&
            page <= W5100_BUFFER_PAGE_LAST)
        {
            g_w5100_buffers[
                (unsigned)(page - W5100_BUFFER_PAGE_FIRST) * PAGE_SIZE + offset] = value;
            return true;
        }

        if (page >= 0xC0 && page <= 0xDF)
        {
            g_sram[(unsigned)(page - 0xC0) * PAGE_SIZE + offset] = value;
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
}

void spectranet_init(const char* ini_path)
{
    g_enabled = false;
    g_page_a = 0;
    g_page_b = 0;
    g_control = 0;
    g_trap_address = 0;
    g_trap_low_pending = false;

    memset(g_flash, 0xFF, sizeof(g_flash));
    memset(g_sram, 0x00, sizeof(g_sram));
    w5100_reset();

    if (!ini_path || !ini_path[0])
        return;

    g_enabled = GetPrivateProfileIntA("SPECTRANET", "Enabled", 0, ini_path) != 0;
    if (!g_enabled)
        return;

    char image_path[MAX_PATH] = "spectranet.rom";
    GetPrivateProfileStringA("SPECTRANET", "FlashImage", "spectranet.rom",
        image_path, sizeof(image_path), ini_path);

    FILE* image = fopen(image_path, "rb");
    if (image)
    {
        const size_t loaded = fread(g_flash, 1, sizeof(g_flash), image);
        fclose(image);
        printf("Spectranet: enabled, flash image loaded (%u/%u bytes): %s\n",
            (unsigned)loaded, (unsigned)sizeof(g_flash), image_path);
    }
    else
    {
        printf("Spectranet: enabled, flash image not found: %s (Flash reads as FF)\n",
            image_path);
    }
}

void spectranet_reset()
{
    if (!g_enabled)
        return;

    g_page_a = 0;
    g_page_b = 0;
    g_control = 0x01;
    g_trap_address = 0;
    g_trap_low_pending = false;
    w5100_reset();
}

bool spectranet_is_enabled()
{
    return g_enabled;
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

    port &= 0xFFFF;
    if (port == 0x033B)
    {
        value = g_control;
        return true;
    }

    if (port == 0x023B)
    {
        value = 0xFF;
        return true;
    }

    return false;
}

bool spectranet_port_write(unsigned port, unsigned char value)
{
    if (!g_enabled)
        return false;

    port &= 0xFFFF;
    switch (port)
    {
    case 0x003B:
        g_page_a = value;
        return true;
    case 0x013B:
        g_page_b = value;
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
        }
        return true;
    case 0x033B:
        // PAGEIN and programmable-trap enable are writable control bits.
        g_control = (unsigned char)((g_control & (unsigned char)~0x09) |
            (value & 0x09));
        return true;
    default:
        return false;
    }
}
