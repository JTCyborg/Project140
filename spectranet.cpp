#include "std.h"

#include "spectranet.h"

#include <stdio.h>
#include <string.h>

// Spectranet memory is organized as 4 KiB physical pages:
// Flash 00-1F, W5100 40-47, SRAM C0-DF.
// The CPLD maps fixed Flash page 00 at 0000, page A at 1000,
// page B at 2000, and fixed SRAM page C0 at 3000.
namespace
{
    enum
    {
        PAGE_SIZE = 0x1000,
        FLASH_PAGE_COUNT = 0x20,
        SRAM_PAGE_COUNT = 0x20,
        W5100_REGISTER_SIZE = 0x0800,
        W5100_BUFFER_PAGE_FIRST = 0x44,
        W5100_BUFFER_PAGE_LAST = 0x47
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
            value = offset < W5100_REGISTER_SIZE ?
                g_w5100_registers[offset] : 0xFF;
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

        // Unimplemented/reserved physical pages are not driven by the board.
        value = 0xFF;
        return true;
    }

    static bool write_physical_page(unsigned char page, unsigned offset,
        unsigned char value)
    {
        offset &= PAGE_SIZE - 1;

        // Flash command sequencing/programming is implemented separately;
        // ordinary writes must not turn the ROM array into writable RAM.
        if (page < FLASH_PAGE_COUNT)
            return true;

        if (page == 0x40)
        {
            if (offset < W5100_REGISTER_SIZE)
                g_w5100_registers[offset] = value;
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
    memset(g_w5100_registers, 0x00, sizeof(g_w5100_registers));
    memset(g_w5100_buffers, 0x00, sizeof(g_w5100_buffers));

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
        fread(g_flash, 1, sizeof(g_flash), image);
        fclose(image);
        printf("Spectranet: enabled, flash image loaded: %s\n", image_path);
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
    // The CPLD pages in the fixed boot ROM after a hardware reset.
    g_control = 0x01;
    g_trap_address = 0;
    g_trap_low_pending = false;
    memset(g_w5100_registers, 0x00, sizeof(g_w5100_registers));
    memset(g_w5100_buffers, 0x00, sizeof(g_w5100_buffers));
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

    const unsigned char page = page_for_address(address);
    return read_physical_page(page, address & (PAGE_SIZE - 1), value);
}

bool spectranet_mem_write(unsigned address, unsigned char value)
{
    address &= 0xFFFF;
    if (!g_enabled || !(g_control & 0x01) || address >= 0x4000)
        return false;

    const unsigned char page = page_for_address(address);
    return write_physical_page(page, address & (PAGE_SIZE - 1), value);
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
        // TRAPSET accepts two consecutive OUTI writes: low byte, then high byte.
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
        // Bits 1, 2 and 4-7 are read-only CPLD status inputs.
        // PAGEIN (bit 0) and programmable-trap enable (bit 3) are writable.
        g_control = (unsigned char)((g_control & (unsigned char)~0x09) |
            (value & 0x09));
        return true;
    default:
        return false;
    }
}
