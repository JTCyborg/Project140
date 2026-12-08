#pragma once

// Spectranet hardware interface.
// The device owns the 16 KiB overlay at 0000-3FFF while CPLD PAGEIN is set.
void spectranet_init(const char* ini_path);
void spectranet_reset();
void spectranet_service();
bool spectranet_m1_trap(unsigned address);
bool spectranet_take_pagein();
bool spectranet_take_pageout();
void spectranet_retn(unsigned return_address);
void spectranet_done();
bool spectranet_mem_read(unsigned address, unsigned char& value);
bool spectranet_mem_write(unsigned address, unsigned char value);
bool spectranet_port_read(unsigned port, unsigned char& value);
bool spectranet_port_write(unsigned port, unsigned char value);
bool spectranet_is_enabled();
bool spectranet_irq_pending();
