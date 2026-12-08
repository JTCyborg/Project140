#include "vga_adapter.h"

#ifndef DIVMMC_LOG
#define DIVMMC_LOG(...) ((void)0)
#endif

#include "divmmc.h"
#include "spectranet.h"
#include <stdio.h>

// Source of the most recent xm() read; consumed immediately after opcode fetch.
static int divmmc_last_fetch_source = 0; // 0=base RAM, 1=DivMMC, 2=VGA
static bool divmmc_post_partition_trace = false;
static bool divmmc_post_partition_trace_started = false;
static unsigned divmmc_post_partition_trace_count = 0;
static unsigned divmmc_post_partition_trace_interrupt_count = 0;
static unsigned spectranet_irq_trace_count = 0;
static bool spectranet_irq_instruction_trace_active = false;
static unsigned spectranet_irq_instruction_trace_count = 0;

// Bounded instruction history around DivMMC automap exits.
struct divmmc_instruction_record {
   unsigned pc, next_pc;
   unsigned char opcode, source;
   unsigned char a0, f0, a1, f1;
   unsigned bc0, de0, hl0, sp0;
   unsigned bc1, de1, hl1, sp1;
};
static divmmc_instruction_record divmmc_history[32];
static unsigned divmmc_history_pos = 0;
static unsigned divmmc_history_count = 0;

static unsigned divmmc_history_dump_count = 0;
static bool divmmc_device_error_context_dumped = false;
static bool divmmc_post_unmap_trace = false;
static unsigned divmmc_post_unmap_trace_count = 0;

// Bounded memory-access tracing for the BETADISK initializer (#2000) and
// the post-load check called at #2686. These flags are controlled by step().
static bool divmmc_beta_mem_trace_active = false;
static bool divmmc_postload_mem_trace_active = false;
static unsigned divmmc_beta_mem_read_count = 0;
static unsigned divmmc_beta_mem_write_count = 0;
static unsigned divmmc_postload_mem_read_count = 0;
static unsigned divmmc_postload_mem_write_count = 0;


// Адрес может превышать 0xFFFF
// (чтобы в каждой команде работы с регистрами не делать &= 0xFFFF)
u8 xm(unsigned addr)
{
   addr &= 0xFFFF;
   unsigned char overlay_value;
   divmmc_last_fetch_source = 0;
   if (spectranet_mem_read(addr, overlay_value))
       return overlay_value;
   if (isa_vga_adapter_mem_read(addr, overlay_value)) {
       divmmc_last_fetch_source = 2;
       return overlay_value;
   }

   // Read the underlying machine memory first, then let the active Spectron-
   // style ShadowRom overlay substitute the byte from DivMMC memory.
   u8 value;
#ifdef MOD_GSZ80
   if (temp.gsdmaon && ((addr & 0xc000)==0) && (bankr[0] >= ROM_BASE_M))
    {
     value = GSRAM_M[(temp.gsdmaaddr-1) & 0x1FFFFF];
     temp.gsdmaaddr++;
     temp.gsdmaaddr &= 0x1FFFFF;
     z80gs::flush_gs_z80();
    }
   else
#endif
   if((conf.mem_model == MM_ATM3) && (comp.pBF & 4) && ((addr & 0xF800) == 0))
   {
       unsigned idx = (addr >> 3) | ((addr & 7) << 8);
       value = fontatm2[idx];
   }
   else
   {
       value = *am_r(addr);
   }

   // Keep only a few samples; the bank transition itself is traced in set_banks().
   static unsigned divmmc_vector_read_samples = 0;
   if (divmmc_vector_read_samples < 12 && cpu.pc <= 0x0013 && addr <= 0x0012) {
      ++divmmc_vector_read_samples;
      ((void)0);
   }

   if (divmmc_mem_read(addr, overlay_value)) {
       divmmc_last_fetch_source = 1;
       return overlay_value;
   }
   return value;
}

unsigned char rm(unsigned addr)
{
   addr &= 0xFFFF;

#ifdef Z80_DBG
   unsigned char *membit = membits + (addr & 0xFFFF);
   *membit |= MEMBITS_R;
   dbgbreak |= (*membit & MEMBITS_BPR);
   cpu.dbgbreak |= (*membit & MEMBITS_BPR);
#endif

   unsigned char value = xm(addr);
   unsigned pc = cpu.pc & 0xFFFF;
   if (divmmc_beta_mem_trace_active && divmmc_beta_mem_read_count < 2048) {
      DIVMMC_LOG("[DIVMMC] BETA-MEM R N=%u PC=%04X ADDR=%04X VALUE=%02X SRC=%u\n",
         ++divmmc_beta_mem_read_count, pc, addr, value,
         (unsigned)divmmc_last_fetch_source);
   } else if (divmmc_postload_mem_trace_active &&
              divmmc_postload_mem_read_count < 1024) {
      DIVMMC_LOG("[DIVMMC] POSTLOAD-MEM R N=%u PC=%04X ADDR=%04X VALUE=%02X SRC=%u\n",
         ++divmmc_postload_mem_read_count, pc, addr, value,
         (unsigned)divmmc_last_fetch_source);
   }
   // Trace the actual MBR partition-table fields, its signature and the
   // ESXDOS scratch buffer while the ROM performs its partition lookup.
   if (pc >= 0x0900 && pc <= 0x0C50 &&
       (((addr >= 0x3FBE && addr <= 0x3FCF) ||
         addr == 0x3FFE || addr == 0x3FFF) ||
        (addr >= 0x50E0 && addr <= 0x50FF))) {
      static unsigned divmmc_partition_check_read_count = 0;
      if (divmmc_partition_check_read_count < 256) {
         unsigned slot = (addr >> 14) & 3;
         unsigned char *mapped = am_r(addr);
         ((void)0);
      }
      // Start tracing on the first real MBR signature/partition-entry read.
      // This avoids relying on a guessed ESXDOS ROM address or RAM write.
      if (!divmmc_post_partition_trace_started &&
          (addr == 0x3FFE || addr == 0x3FFF ||
           (addr >= 0x3FBE && addr <= 0x3FCF))) {
         divmmc_post_partition_trace_started = true;
         divmmc_post_partition_trace = true;
         divmmc_post_partition_trace_count = 0;
         ((void)0);
      }
   }
   return value;
}

// Àäðåñ ìîæåò ïðåâûøàòü 0xFFFF
// (÷òîáû â êàæäîé êîìàíäå ðàáîòû ñ ðåãèñòðàìè íå äåëàòü &= 0xFFFF)
void wm(unsigned addr, unsigned char val)
{
   addr &= 0xFFFF;
#ifdef Z80_DBG
   unsigned char *membit = membits + (addr & 0xFFFF);
   *membit |= MEMBITS_W;
   dbgbreak |= (*membit & MEMBITS_BPW);
   cpu.dbgbreak |= (*membit & MEMBITS_BPW);
#endif
   const bool trace_beta_write = divmmc_beta_mem_trace_active &&
      divmmc_beta_mem_write_count < 2048;
   const bool trace_postload_write = divmmc_postload_mem_trace_active &&
      divmmc_postload_mem_write_count < 1024;
   if (spectranet_mem_write(addr, val))
      return;
   if (isa_vga_adapter_mem_write(addr, val)) {
      if (trace_beta_write)
         DIVMMC_LOG("[DIVMMC] BETA-MEM W N=%u PC=%04X ADDR=%04X VALUE=%02X TARGET=VGA\n",
            ++divmmc_beta_mem_write_count, cpu.pc & 0xFFFF, addr, val);
      else if (trace_postload_write)
         DIVMMC_LOG("[DIVMMC] POSTLOAD-MEM W N=%u PC=%04X ADDR=%04X VALUE=%02X TARGET=VGA\n",
            ++divmmc_postload_mem_write_count, cpu.pc & 0xFFFF, addr, val);
      return;
   }
   // Match Spectron DivMmcMemory.Write(): while ShadowRom is active,
   // DivMMC consumes writes in 0000-3FFF even when the selected bank is
   // write-protected; the underlying Spectrum memory must not receive them.
   const bool divmmc_consumed_write = divmmc_mem_write(addr, val);
   if (trace_beta_write)
      DIVMMC_LOG("[DIVMMC] BETA-MEM W N=%u PC=%04X ADDR=%04X VALUE=%02X TARGET=%s\n",
         ++divmmc_beta_mem_write_count, cpu.pc & 0xFFFF, addr, val,
         divmmc_consumed_write ? "DIVMMC" : "BASE");
   else if (trace_postload_write)
      DIVMMC_LOG("[DIVMMC] POSTLOAD-MEM W N=%u PC=%04X ADDR=%04X VALUE=%02X TARGET=%s\n",
         ++divmmc_postload_mem_write_count, cpu.pc & 0xFFFF, addr, val,
         divmmc_consumed_write ? "DIVMMC" : "BASE");
   if (divmmc_consumed_write) return;
#ifdef MOD_GSZ80
   if (temp.gsdmaon && ((addr & 0xc000)==0) && (bankr[0] >= ROM_BASE_M))
    {
     GSRAM_M[temp.gsdmaaddr] = val;
     temp.gsdmaaddr++;
     temp.gsdmaaddr &= 0x1FFFFF;
     z80gs::flush_gs_z80();
    }
#endif
#ifdef MOD_VID_VD
   if (comp.vdbase && (unsigned)((addr & 0xFFFF) - 0x4000) < 0x1800)
   {
       comp.vdbase[addr & 0x1FFF] = val;
       return;
   }
#endif
   if((conf.mem_model == MM_ATM3) && (comp.pBF & 4) && ((addr & 0xF800) == 0))
   {
       unsigned idx = (addr >> 3) | ((addr & 7) << 8);
       fontatm2[idx] = val;
       update_screen();
       return;
   }
   unsigned char *a = bankw[(addr >> 14) & 3];
#ifndef TRASH_PAGE
   if (!a)
       return;
#endif
   a += (addr & (PAGE-1));
   if ((cpu.pc & 0xFFFF) >= 0x0900 && (cpu.pc & 0xFFFF) <= 0x0BFF &&
       addr >= 0x50D0 && addr <= 0x5110) {
      static unsigned divmmc_partition_lookup_atm_writes = 0;
      if (divmmc_partition_lookup_atm_writes < 128) {
         ((void)0);
      }
      if (!divmmc_post_partition_trace_started && !divmmc_post_partition_trace && (cpu.pc & 0xFFFF) == 0x0BBD) {
         divmmc_post_partition_trace_started = true;
         divmmc_post_partition_trace = true;
         divmmc_post_partition_trace_count = 0;
         ((void)0);
      }
   }
   if ((unsigned)(a - temp.base_2) < 0x1B00)
   {
      if (*a == val)
          return;
      update_screen();
   }
   *a = val;
}

Z80INLINE unsigned char m1_cycle(Z80 *cpu)
{
   if ((conf.mem_model == MM_PENTAGON) &&
       ((comp.pEFF7 & (EFF7_CMOS | EFF7_4BPP)) == (EFF7_CMOS | EFF7_4BPP)))
       temp.offset_vscroll++;
   if ((conf.mem_model == MM_PENTAGON) &&
      ((comp.pEFF7 & (EFF7_384 | EFF7_4BPP)) == (EFF7_384 | EFF7_4BPP)))
       temp.offset_hscroll++;
   const unsigned fetch_address = cpu->pc & 0xFFFF;
   divmmc_m1_pre_fetch(fetch_address);
   cpu->r_low++;
   cpu->t += 4;

   // Spectranet CPLD traps are part of the real CPU M1 cycle. This is the
   // opcode-fetch path used by step(); the similarly named TMainZ80 wrapper
   // in vars.cpp is not the path used by this interpreter loop.
   static bool spectranet_pageout_trace_active = false;
   static unsigned spectranet_pageout_trace_count = 0;
   static unsigned spectranet_boot_trace_count = 0;
   if (cpu->GetIdx() == 0)
   {
      if (!cpu->nmi_in_progress && spectranet_m1_trap(fetch_address))
      {
         cpu->nmi_in_progress = true;
         ::m_nmi(RM_NOCHANGE);
      }
      // The fixed CALL trap pages the overlay in without an NMI. Rebuild
      // the bank map before fetching the opcode at 3FF8-3FFF.
      if (spectranet_take_pagein())
      {
         set_banks();
         printf("[SPECTRANET] PAGEIN CALL-TRAP PC=%04X BANK0=%08lX FLAGS=%08lX\r\n",
            cpu->pc & 0xFFFF, (unsigned long)(bankr[0] - memory),
            (unsigned long)comp.flags);
         fflush(stdout);
      }
   }

   const unsigned trace_pc = cpu->pc & 0xFFFF;
   unsigned char opcode = xm(cpu->pc++);
   // The Spectranet UNPAGE pulse is generated at the end of the M1 cycle:
   // fetch the RET from the overlay first, then expose the Spectrum ROM.
   if (cpu->GetIdx() == 0 && spectranet_take_pageout())
   {
      set_banks();
      spectranet_pageout_trace_active = true;
      spectranet_pageout_trace_count = 0;
      printf("[SPECTRANET] PAGEOUT PC=%04X SP=%04X BANK0=%08lX FLAGS=%08lX\r\n",
         trace_pc, cpu->sp & 0xFFFF,
         (unsigned long)(bankr[0] - memory), (unsigned long)comp.flags);
      fflush(stdout);
   }
   if (cpu->GetIdx() == 0 && spectranet_is_enabled() &&
       spectranet_boot_trace_count < 512)
   {
      printf("[SPECTRANET] BOOT #%03u PC=%04X OP=%02X NEXT=%04X SP=%04X BANK0=%08lX FLAGS=%08lX NMI=%u\r\n",
         ++spectranet_boot_trace_count, trace_pc, opcode, cpu->pc & 0xFFFF,
         cpu->sp & 0xFFFF, (unsigned long)(bankr[0] - memory),
         (unsigned long)comp.flags, cpu->nmi_in_progress ? 1U : 0U);
      fflush(stdout);
   }
   // The R1002.1 reset delay is a BC countdown at 00CF-00D5.
   // Log its progress independently of the bounded instruction trace.
   if (cpu->GetIdx() == 0 && spectranet_is_enabled())
   {
      if (trace_pc == 0x00D5 &&
          ((cpu->bc16 & 0x0FFF) == 0x0FFF || cpu->bc16 == 1 || cpu->bc16 == 0))
      {
         printf("[SPECTRANET] RESET-DELAY BC=%04X AF=%04X IX=%04X PC=%04X\r\n",
            cpu->bc16, cpu->af & 0xFFFF, cpu->ix & 0xFFFF, trace_pc);
         fflush(stdout);
      }
      if (trace_pc == 0x00D6)
      {
         printf("[SPECTRANET] RESET-DELAY-EXIT BC=%04X AF=%04X IX=%04X\r\n",
            cpu->bc16, cpu->af & 0xFFFF, cpu->ix & 0xFFFF);
         fflush(stdout);
      }
   }
   if (cpu->GetIdx() == 0 && spectranet_pageout_trace_active)
   {
      printf("[SPECTRANET] M1 #%02u PC=%04X OP=%02X NEXT=%04X BANK0=%08lX\r\n",
         ++spectranet_pageout_trace_count, trace_pc, opcode, cpu->pc & 0xFFFF,
         (unsigned long)(bankr[0] - memory));
      fflush(stdout);
      if (spectranet_pageout_trace_count >= 64)
         spectranet_pageout_trace_active = false;
   }

   // Preserve and report the actual M1 opcode-fetch bus transaction.
   if ((fetch_address >= 0x3D80 && fetch_address <= 0x3D90) ||
       fetch_address == 0x0010) {
      static unsigned divmmc_entry_m1_samples = 0;
      if (divmmc_entry_m1_samples < 512) {
         ((void)0);
         ++divmmc_entry_m1_samples;
      }
   }
   divmmc_m1_post_fetch();
   return opcode;
}

//#include "z80/cmd.cpp"

void Z80FAST step()
{
   // DivMMC active: suppress Beta/TR-DOS ROM transitions and WD traps.
   if (!divmmc_enabled() && (comp.flags & CF_SETDOSROM))
   {
      if (cpu.pch == 0x3D)
      {
           comp.flags |= CF_TRDOS;
           set_banks();
      }
   }
   else if (!divmmc_enabled() && (comp.flags & CF_LEAVEDOSADR))
   {
      if (cpu.pch & 0xC0) // PC > 3FFF closes TR-DOS
      {
         close_dos: comp.flags &= ~CF_TRDOS;
         set_banks();
      }
      if (conf.trdos_traps)
          comp.wd.trdos_traps();
   }
   else if (!divmmc_enabled() && (comp.flags & CF_LEAVEDOSRAM))
   {
      // executing RAM closes TR-DOS
      if (bankr[(cpu.pc >> 14) & 3] < RAM_BASE_M+PAGE*MAX_RAM_PAGES)
          goto close_dos;
      if (conf.trdos_traps)
          comp.wd.trdos_traps();
   }

   if (conf.tape_traps && (cpu.pc & 0xFFFF) == 0x056B)
       tape_traps();

   if (!comp.tape.stopped && !conf.sound.enabled)
       fast_tape();

//todo if(comp.turbo)cpu.t-=tbias[cpu.dt]
   if (cpu.pch & temp.evenM1_C0)
       cpu.t += (cpu.t & 1);
//~todo
//[vv]   unsigned oldt=cpu.t; //0.37
   unsigned instruction_pc = cpu.pc & 0xFFFF;
   // Snapshot DivMMC mapping before opcode fetch: fetching 1FFA may unmap it.
   const bool divmmc_mapped_before_fetch = divmmc_enabled();
   static unsigned divmmc_rom_pc_trace_remaining = 0;
   if (conf.mem_model == MM_PENTAGON && divmmc_enabled() &&
       instruction_pc == 0x60FE && divmmc_rom_pc_trace_remaining == 0)
       divmmc_rom_pc_trace_remaining = 64;
   const bool trace_rom_pc = divmmc_rom_pc_trace_remaining != 0;
   unsigned char* const trace_bank0_before = trace_rom_pc ? bankr[0] : 0;
   if (trace_rom_pc) {
       ((void)0);
       if (instruction_pc == 0x0000)
           ((void)0);
   }
   instruction_log_before(&cpu,0,(unsigned __int64)comp.t_states+cpu.t);
   unsigned char opcode = m1_cycle(&cpu);
   const unsigned char instruction_source = (unsigned char)divmmc_last_fetch_source;
   if (trace_rom_pc)
       ((void)0);
   const unsigned trace_a = cpu.a, trace_f = cpu.f;
   const unsigned trace_bc = cpu.bc & 0xFFFF, trace_de = cpu.de & 0xFFFF;
   const unsigned trace_hl = cpu.hl & 0xFFFF, trace_sp = cpu.sp & 0xFFFF;
   const unsigned trace_ix = cpu.ix & 0xFFFF, trace_iy = cpu.iy & 0xFFFF;

   // Focused post-load trace. It follows the ROM startup sequence, the
   // BETADISK initializer call, and the post-load routine at #2686.
   // This is observational only; no CPU state or memory is modified.
   static bool divmmc_beta_init_trace_active = false;
   static unsigned divmmc_beta_init_trace_count = 0;
   static bool divmmc_postload_trace_active = false;
   static unsigned divmmc_postload_trace_count = 0;
   if (divmmc_mapped_before_fetch && instruction_pc == 0x03E0 &&
       opcode == 0xCD) {
      divmmc_beta_init_trace_active = true;
      divmmc_beta_init_trace_count = 0;
      divmmc_beta_mem_trace_active = true;
      divmmc_beta_mem_read_count = 0;
      divmmc_beta_mem_write_count = 0;
      DIVMMC_LOG("[DIVMMC] BETA-INIT-BEGIN PC=%04X TARGET=%04X A=%02X F=%02X "
         "BC=%04X DE=%04X HL=%04X SP=%04X\n",
         instruction_pc, (unsigned)rm((instruction_pc + 1) & 0xFFFF) |
            ((unsigned)rm((instruction_pc + 2) & 0xFFFF) << 8),
         trace_a & 0xFF, trace_f & 0xFF, trace_bc, trace_de, trace_hl,
         trace_sp);
   }
   if (divmmc_mapped_before_fetch && instruction_pc == 0x0258 &&
       opcode == 0xCD) {
      divmmc_postload_trace_active = true;
      divmmc_postload_trace_count = 0;
      divmmc_postload_mem_trace_active = true;
      divmmc_postload_mem_read_count = 0;
      divmmc_postload_mem_write_count = 0;
      DIVMMC_LOG("[DIVMMC] POSTLOAD-BEGIN PC=%04X TARGET=%04X A=%02X F=%02X "
         "BC=%04X DE=%04X HL=%04X SP=%04X\n",
         instruction_pc, (unsigned)rm((instruction_pc + 1) & 0xFFFF) |
            ((unsigned)rm((instruction_pc + 2) & 0xFFFF) << 8),
         trace_a & 0xFF, trace_f & 0xFF, trace_bc, trace_de, trace_hl,
         trace_sp);
   }
   const bool divmmc_startup_instruction =
      divmmc_mapped_before_fetch &&
      ((instruction_pc >= 0x020B && instruction_pc <= 0x0279) ||
       (instruction_pc >= 0x03D7 && instruction_pc <= 0x03E6));
   const bool divmmc_beta_init_instruction =
      divmmc_beta_init_trace_active;
   const bool divmmc_postload_instruction =
      divmmc_postload_trace_active;

   // Trace ESXDOS RST08 file APIs. APICALL exchanges the caller's return
   // address with HL at #0998, dispatches the API, then returns to #09B8.
   // Capture input registers/path and the API's actual output registers.
   struct DivMMCAPITraceFrame {
      unsigned code, return_pc, a, f, bc, de, hl, ix, iy, sp;
      char path[80];
   };
   static DivMMCAPITraceFrame divmmc_api_trace_stack[16];
   static unsigned divmmc_api_trace_depth = 0;
   if (divmmc_mapped_before_fetch && instruction_pc == 0x0010)
      divmmc_api_trace_depth = 0;
   if (divmmc_mapped_before_fetch && instruction_pc == 0x0998) {
      const unsigned return_pc = (unsigned)rm(cpu.sp) |
         ((unsigned)rm((cpu.sp + 1) & 0xFFFF) << 8);
      const unsigned api_code = rm(return_pc);
      if (divmmc_api_trace_depth < 16) {
         DivMMCAPITraceFrame& frame =
            divmmc_api_trace_stack[divmmc_api_trace_depth++];
         frame.code = api_code;
         frame.return_pc = return_pc;
         frame.a = cpu.a & 0xFF;
         frame.f = cpu.f & 0xFF;
         frame.bc = cpu.bc & 0xFFFF;
         frame.de = cpu.de & 0xFFFF;
         frame.hl = cpu.hl & 0xFFFF;
         frame.ix = cpu.ix & 0xFFFF;
         frame.iy = cpu.iy & 0xFFFF;
         frame.sp = cpu.sp & 0xFFFF;
         frame.path[0] = 0;
         if (api_code == 0x9A) {
            unsigned p = frame.hl;
            unsigned n = 0;
            while (n < sizeof(frame.path) - 1) {
               const unsigned char ch = rm(p++ & 0xFFFF);
               if (!ch) break;
               frame.path[n++] = (ch >= 32 && ch < 127) ? (char)ch : '?';
            }
            frame.path[n] = 0;
         }
         if (api_code == 0x9A || api_code == 0x9B || api_code == 0x9D) {
            DIVMMC_LOG("[DIVMMC] API-IN CODE=%02X RET=%04X A=%02X F=%02X "
               "BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X PATH=%s\n",
               frame.code, frame.return_pc, frame.a, frame.f, frame.bc,
               frame.de, frame.hl, frame.ix, frame.iy, frame.sp, frame.path);
         }
      }
   }
   if (divmmc_mapped_before_fetch && instruction_pc == 0x09B8 &&
       divmmc_api_trace_depth) {
      DivMMCAPITraceFrame& frame =
         divmmc_api_trace_stack[--divmmc_api_trace_depth];
      if (frame.code == 0x9A || frame.code == 0x9B || frame.code == 0x9D) {
         DIVMMC_LOG("[DIVMMC] API-OUT CODE=%02X RET=%04X A=%02X F=%02X "
            "BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X\n",
            frame.code, frame.return_pc, cpu.a & 0xFF, cpu.f & 0xFF,
            cpu.bc & 0xFFFF, cpu.de & 0xFFFF, cpu.hl & 0xFFFF,
            cpu.ix & 0xFFFF, cpu.iy & 0xFFFF, cpu.sp & 0xFFFF);
      }
   }

   // Compact execution trace for DivMMC RST/interrupt-vector handoff.
   // It records the caller (RST 38), the mapped 0038 stub and its 1FFA return,
   // without changing paging or CPU execution.
   const bool divmmc_vector_trace = divmmc_mapped_before_fetch &&
       (instruction_pc == 0x0038 || instruction_pc == 0x1FFA ||
        (opcode == 0xFF && instruction_pc < 0x4000));
   const unsigned divmmc_stack_before = divmmc_vector_trace ?
       ((unsigned)rm(cpu.sp) | ((unsigned)rm((cpu.sp + 1) & 0xFFFF) << 8)) : 0;
   const bool divmmc_handoff_trace =
       divmmc_mapped_before_fetch &&
       (instruction_pc == 0x0010 || instruction_pc == 0x1FFB ||
        (instruction_pc >= 0x0110 && instruction_pc <= 0x0130) ||
        (instruction_pc >= 0x0260 && instruction_pc <= 0x0278) ||
        (instruction_pc >= 0x3DFD && instruction_pc <= 0x3E10));
   const unsigned handoff_stack_before = divmmc_handoff_trace ?
       ((unsigned)rm(cpu.sp) | ((unsigned)rm((cpu.sp + 1) & 0xFFFF) << 8)) : 0;
   // One-shot DivMMC control-flow trace: start at the ESXDOS entry vector
   // and record each Z80 control-transfer instruction with its actual NEXT PC.
   static bool divmmc_flow_trace_started = false;
   static bool divmmc_flow_trace_active = false;
   static unsigned divmmc_flow_trace_count = 0;
   if (!divmmc_flow_trace_started && divmmc_mapped_before_fetch &&
       instruction_pc == 0x0010) {
      divmmc_flow_trace_started = true;
      divmmc_flow_trace_active = true;
      divmmc_flow_trace_count = 0;
      DIVMMC_LOG("[DIVMMC] FLOW-BEGIN PC=%04X OP=%02X SRC=%u A=%02X F=%02X "
         "BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X\n",
         instruction_pc, opcode, (unsigned)instruction_source,
         trace_a & 0xFF, trace_f & 0xFF, trace_bc, trace_de, trace_hl,
         (unsigned)(cpu.ix & 0xFFFF), (unsigned)(cpu.iy & 0xFFFF), trace_sp);
   }
   const unsigned char flow_opcode2 = (opcode == 0xED || opcode == 0xDD ||
      opcode == 0xFD) ? rm((instruction_pc + 1) & 0xFFFF) : 0;
   const bool divmmc_flow_instruction =
      opcode == 0x10 || opcode == 0x18 ||
      opcode == 0x20 || opcode == 0x28 ||
      opcode == 0x30 || opcode == 0x38 ||
      opcode == 0xC3 || opcode == 0xC9 || opcode == 0xCD ||
      opcode == 0xE9 ||
      (opcode & 0xC7) == 0xC0 || // RET cc
      (opcode & 0xC7) == 0xC2 || // JP cc
      (opcode & 0xC7) == 0xC4 || // CALL cc
      (opcode & 0xC7) == 0xC7 || // RST
      ((opcode == 0xED) &&
         (flow_opcode2 == 0x45 || flow_opcode2 == 0x4D ||
          (flow_opcode2 & 0xF4) == 0xB0)) ||
      ((opcode == 0xDD || opcode == 0xFD) && flow_opcode2 == 0xE9);
   const unsigned divmmc_flow_stack = divmmc_flow_trace_active &&
      divmmc_flow_instruction ?
      ((unsigned)rm(cpu.sp) |
       ((unsigned)rm((cpu.sp + 1) & 0xFFFF) << 8)) : 0;
   (normal_opcode[opcode])(&cpu);

   if (divmmc_startup_instruction || divmmc_beta_init_instruction ||
       divmmc_postload_instruction) {
      const bool is_beta_init = divmmc_beta_init_instruction;
      const bool is_postload = divmmc_postload_instruction;
      const unsigned trace_count = is_beta_init ?
         ++divmmc_beta_init_trace_count :
         (is_postload ? ++divmmc_postload_trace_count : 0);
      if ((!is_beta_init || trace_count <= 2048) &&
          (!is_postload || trace_count <= 2048)) {
         DIVMMC_LOG("[DIVMMC] %s PC=%04X OP=%02X SRC=%u "
            "A0=%02X F0=%02X BC0=%04X DE0=%04X HL0=%04X "
            "IX0=%04X IY0=%04X SP0=%04X STACK0=%04X "
            "NEXT=%04X A1=%02X F1=%02X BC1=%04X DE1=%04X HL1=%04X "
            "IX1=%04X IY1=%04X SP1=%04X\n",
            is_beta_init ? "BETA-INIT-INSN" :
               (is_postload ? "POSTLOAD-INSN" : "STARTUP-INSN"),
            instruction_pc, opcode, (unsigned)instruction_source,
            trace_a & 0xFF, trace_f & 0xFF, trace_bc, trace_de, trace_hl,
            trace_ix, trace_iy, trace_sp,
            (unsigned)rm(trace_sp) |
               ((unsigned)rm((trace_sp + 1) & 0xFFFF) << 8),
            (unsigned)(cpu.pc & 0xFFFF), cpu.a & 0xFF, cpu.f & 0xFF,
            cpu.bc & 0xFFFF, cpu.de & 0xFFFF, cpu.hl & 0xFFFF,
            cpu.ix & 0xFFFF, cpu.iy & 0xFFFF, cpu.sp & 0xFFFF);
      }
      if (is_beta_init &&
          (instruction_pc == 0x03E6 || trace_count >= 2048)) {
         DIVMMC_LOG("[DIVMMC] BETA-INIT-END REASON=%s COUNT=%u "
            "PC=%04X NEXT=%04X A=%02X F=%02X\n",
            instruction_pc == 0x03E6 ? "RETURN" : "LIMIT",
            trace_count, instruction_pc, (unsigned)(cpu.pc & 0xFFFF),
            cpu.a & 0xFF, cpu.f & 0xFF);
         divmmc_beta_init_trace_active = false;
      }
      if (is_postload &&
          (instruction_pc == 0x0260 || trace_count >= 2048)) {
         DIVMMC_LOG("[DIVMMC] POSTLOAD-END REASON=%s COUNT=%u "
            "PC=%04X NEXT=%04X A=%02X F=%02X\n",
            instruction_pc == 0x0260 ? "BOOT-ERR-BRANCH" : "LIMIT",
            trace_count, instruction_pc, (unsigned)(cpu.pc & 0xFFFF),
            cpu.a & 0xFF, cpu.f & 0xFF);
         divmmc_postload_trace_active = false;
      }
   }
   // Keep memory tracing alive after the instruction-trace cap; stop only
   // when the wrapper returns or the post-load path reaches its branch.
   if (divmmc_beta_mem_trace_active && instruction_pc == 0x03E6) {
      DIVMMC_LOG("[DIVMMC] BETA-MEM-END READS=%u WRITES=%u\n",
         divmmc_beta_mem_read_count, divmmc_beta_mem_write_count);
      divmmc_beta_mem_trace_active = false;
   }
   if (divmmc_postload_mem_trace_active && instruction_pc == 0x0260) {
      DIVMMC_LOG("[DIVMMC] POSTLOAD-MEM-END READS=%u WRITES=%u\n",
         divmmc_postload_mem_read_count, divmmc_postload_mem_write_count);
      divmmc_postload_mem_trace_active = false;
   }

   if (divmmc_flow_trace_active && divmmc_flow_instruction) {
      if (divmmc_flow_trace_count < 32768) {
         DIVMMC_LOG("[DIVMMC] FLOW n=%u PC=%04X OP=%02X OP2=%02X NEXT=%04X "
            "SRC=%u A0=%02X F0=%02X BC0=%04X DE0=%04X HL0=%04X "
            "SP0=%04X STACK0=%04X A1=%02X F1=%02X SP1=%04X DIVMMC=%d\n",
            ++divmmc_flow_trace_count, instruction_pc, opcode,
            flow_opcode2, (unsigned)(cpu.pc & 0xFFFF),
            (unsigned)instruction_source, trace_a & 0xFF, trace_f & 0xFF,
            trace_bc, trace_de, trace_hl, trace_sp, divmmc_flow_stack,
            cpu.a, cpu.f, (unsigned)(cpu.sp & 0xFFFF),
            divmmc_mapped_before_fetch ? 1 : 0);
      } else {
         DIVMMC_LOG("[DIVMMC] FLOW-END reason=LIMIT count=%u PC=%04X\n",
            divmmc_flow_trace_count, instruction_pc);
         divmmc_flow_trace_active = false;
      }
      if (divmmc_flow_trace_active && (cpu.pc & 0xFFFF) == 0x0001) {
         DIVMMC_LOG("[DIVMMC] FLOW-END reason=ZX-BASIC count=%u FROM=%04X OP=%02X\n",
            divmmc_flow_trace_count, instruction_pc, opcode);
         divmmc_flow_trace_active = false;
      }
   }
   if (divmmc_handoff_trace) {
       static unsigned divmmc_handoff_trace_count = 0;
       if (divmmc_handoff_trace_count < 1024) {
           DIVMMC_LOG("[DIVMMC] CPU-HANDOFF n=%u PC=%04X OP=%02X SRC=%u NEXT=%04X "
               "A=%02X F=%02X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X "
               "SP0=%04X SP1=%04X STACK0=%04X\n",
               divmmc_handoff_trace_count++, instruction_pc, opcode,
               (unsigned)instruction_source, (unsigned)(cpu.pc & 0xFFFF),
               trace_a & 0xFF, trace_f & 0xFF,
               trace_bc, trace_de, trace_hl,
               (unsigned)(cpu.ix & 0xFFFF), (unsigned)(cpu.iy & 0xFFFF),
               trace_sp, (unsigned)(cpu.sp & 0xFFFF), handoff_stack_before);
       }
   }
   if (divmmc_vector_trace) {
       static unsigned divmmc_vector_trace_count = 0;
       if (divmmc_vector_trace_count < 256) {
           const unsigned stack_after = (unsigned)rm(cpu.sp) |
               ((unsigned)rm((cpu.sp + 1) & 0xFFFF) << 8);
           DIVMMC_LOG("[DIVMMC] CPU-TRACE n=%u PC=%04X OP=%02X SRC=%u NEXT=%04X "
               "SP0=%04X SP1=%04X STACK0=%04X STACK1=%04X "
               "A0=%02X F0=%02X A1=%02X F1=%02X\n",
               divmmc_vector_trace_count++, instruction_pc, opcode,
               (unsigned)instruction_source, (unsigned)(cpu.pc & 0xFFFF),
               trace_sp, (unsigned)(cpu.sp & 0xFFFF), divmmc_stack_before,
               stack_after, trace_a & 0xFF, trace_f & 0xFF,
               cpu.a, cpu.f);
       }
   }
   if (trace_rom_pc) {
       ((void)0);
       --divmmc_rom_pc_trace_remaining;
       if ((cpu.pc & 0xFFFF) == 0x0000)
           ((void)0);
   }

   // Save every executed instruction in a 32-entry ring. When the M1
   // fetch at 1FF8-1FFF unmaps DivMMC, print the history after that
   // instruction has executed, so the trace includes its real outcome.
   {
       divmmc_instruction_record& r = divmmc_history[divmmc_history_pos];
       r.pc = instruction_pc;
       r.next_pc = cpu.pc & 0xFFFF;
       r.opcode = opcode;
       r.source = instruction_source;
       r.a0 = (unsigned char)trace_a; r.f0 = (unsigned char)trace_f;
       r.a1 = cpu.a; r.f1 = cpu.f;
       r.bc0 = trace_bc; r.de0 = trace_de; r.hl0 = trace_hl; r.sp0 = trace_sp;
       r.bc1 = cpu.bc & 0xFFFF; r.de1 = cpu.de & 0xFFFF;
       r.hl1 = cpu.hl & 0xFFFF; r.sp1 = cpu.sp & 0xFFFF;
       divmmc_history_pos = (divmmc_history_pos + 1) & 31;
       if (divmmc_history_count < 32) ++divmmc_history_count;
   }
   // Capture execution immediately AFTER the first automap exit.
   // The pre-exit ring alone cannot show where the RET at 1FFA goes next.
   if (divmmc_post_unmap_trace && divmmc_post_unmap_trace_count < 64) {
       const unsigned post_unmap_slot = (instruction_pc >> 14) & 3;
       unsigned char *post_unmap_map = am_r(instruction_pc);
       unsigned char *post_unmap_bank = bankr[post_unmap_slot];
       const unsigned post_unmap_base_value = post_unmap_map ? *post_unmap_map : 0x100;
       ((void)0);
       if (divmmc_post_unmap_trace_count == 64) {
           divmmc_post_unmap_trace = false;
           ((void)0);
       }
   }

   // 0196 is a generic ROM string-output helper, not a unique error path.
   // Record each call's caller state and the actual string addressed by HL.
   if (instruction_pc == 0x0196 && opcode == 0xCD) {
       static unsigned divmmc_string_call_count = 0;
       if (divmmc_string_call_count < 16) {
           static const char* source_name[] = { "BASE", "DIVMMC", "VGA" };
           unsigned call_no = divmmc_string_call_count++;
           ((void)0);
           unsigned first = (divmmc_history_pos + 32 - divmmc_history_count) & 31;
           for (unsigned i = 0; i < divmmc_history_count; ++i) {
               const divmmc_instruction_record& r = divmmc_history[(first + i) & 31];
               const char* src = r.source < 3 ? source_name[r.source] : "UNKNOWN";
               ((void)0);
           }
           ((void)0);
           for (unsigned i = 0; i < 48; ++i) {
               unsigned char ch = rm((cpu.hl + i) & 0xFFFF);
               ((void)0);
               if (ch == 0) break;
           }
           ((void)0);
       }
   }

   if (divmmc_take_history_dump_request() && divmmc_history_dump_count < 16) {
       static const char* source_name[] = { "RAM", "DIVMMC", "VGA" };
       ((void)0);
       unsigned first = (divmmc_history_pos + 32 - divmmc_history_count) & 31;
       for (unsigned i = 0; i < divmmc_history_count; ++i) {
           const divmmc_instruction_record& r = divmmc_history[(first + i) & 31];
           const char* src = r.source < 3 ? source_name[r.source] : "UNKNOWN";
           ((void)0);
       }
       ((void)0);
       if (divmmc_history_dump_count == 0) {
           divmmc_post_unmap_trace = true;
           divmmc_post_unmap_trace_count = 0;
       }
       ++divmmc_history_dump_count;

   }

   // MBR fields are read through xm()/divmmc_mem_read(), not necessarily rm().
   // Arm the instruction trace immediately after the CPU instruction that consumed
   // the first partition-table byte.
   if (!divmmc_post_partition_trace_started && divmmc_take_mbr_field_trace_trigger()) {
       divmmc_post_partition_trace_started = true;
       divmmc_post_partition_trace = true;
       divmmc_post_partition_trace_count = 0;
       ((void)0);
   }
   if (divmmc_post_partition_trace) {
       const unsigned next_pc = cpu.pc & 0xFFFF;
       const bool entered_high_ram =
           (next_pc >= 0xC000 && next_pc <= 0xDFFF) &&
           !(instruction_pc >= 0xC000 && instruction_pc <= 0xDFFF);
       if (entered_high_ram) {
           const unsigned op1 = rm((instruction_pc + 1) & 0xFFFF);
           const unsigned op2 = rm((instruction_pc + 2) & 0xFFFF);
           ((void)0);
           divmmc_post_partition_trace = false;
       } else if (divmmc_post_partition_trace_count < 4096) {
           ((void)0);
       } else {
           divmmc_post_partition_trace = false;
           ((void)0);
       }
   }
   if (conf.mem_model == MM_ATM710 && instruction_pc == 0x0110 && opcode == 0xCD) {
       ((void)0);
   }

/* [vv]
//todo if(comp.turbo)cpu.t-=tbias[cpu.t-oldt]
   if( ((conf.mem_model == MM_PENTAGON) && ((comp.pEFF7 & EFF7_GIGASCREEN)==0)) ||
       ((conf.mem_model == MM_ATM710) && (comp.pFF77 & 8)))
       cpu.t -= (cpu.t-oldt) >> 1; //0.37
//~todo
*/
#ifdef Z80_DBG
   if ((comp.flags & CF_PROFROM) && ((membits[0x100] | membits[0x104] | membits[0x108] | membits[0x10C]) & MEMBITS_R))
   {
      if (membits[0x100] & MEMBITS_R)
          set_scorp_profrom(0);
      if (membits[0x104] & MEMBITS_R)
          set_scorp_profrom(1);
      if (membits[0x108] & MEMBITS_R)
          set_scorp_profrom(2);
      if (membits[0x10C] & MEMBITS_R)
          set_scorp_profrom(3);
   }
#endif
   // Advance the DivMMC CPLD's SPI process once per emulated Z80 T-state.
   divmmc_spi_advance_time((unsigned long long)comp.t_states + cpu.t);
}

void z80loop()
{
   cpu.haltpos = 0;

   cpu.int_pend = true;
   // INT check separated from main Z80 loop to improve emulation speed
   while (cpu.t < conf.intlen)
   {
      if(conf.mem_model == MM_ATM3 && nmi_pending)
      {
          nmi_pending = 0;
          cpu.nmi_in_progress = true;
          set_banks();
          m_nmi(RM_NOCHANGE);
          continue;
      }

      const bool spectranet_int = spectranet_irq_pending();
      if ((cpu.int_pend || spectranet_int) && cpu.iff1 && cpu.t != cpu.eipos && // ULA or level-sensitive Spectranet INT
           !((conf.mem_model == MM_ATM710 || conf.mem_model == MM_ATM3) && !(comp.pFF77 & 0x20))) // int enabled by ATM hardware
      {
         unsigned char int_vector = cpu.IntVec();
         if (spectranet_int && spectranet_irq_trace_count < 64) {
            const unsigned pc_before = cpu.pc & 0xFFFF;
            const unsigned sp_before = cpu.sp & 0xFFFF;
            unsigned target = 0x0038;
            unsigned table = 0;
            unsigned char table_lo = 0, table_hi = 0;
            if (cpu.im >= 2) {
               table = (((unsigned)cpu.i << 8) | int_vector) & 0xFFFF;
               table_lo = cpu.MemIf->rm(table);
               table_hi = cpu.MemIf->rm((table + 1) & 0xFFFF);
               target = (unsigned)table_lo | ((unsigned)table_hi << 8);
            }
            printf("Spectranet: IRQ TRACE #%02u PC=%04X SP=%04X I=%02X IM=%u VEC=%02X TABLE=%04X ENTRY=%02X%02X TARGET=%04X\n",
               ++spectranet_irq_trace_count, pc_before, sp_before, cpu.i,
               cpu.im, int_vector, table, table_hi, table_lo, target);
            fflush(stdout);
         }
         if (divmmc_post_partition_trace_started && divmmc_post_partition_trace_interrupt_count < 128) {
            ((void)0);
         }
         if (spectranet_int && !spectranet_irq_instruction_trace_active)
            spectranet_irq_instruction_trace_active = true;
         handle_int(&cpu, int_vector); // Начало обработки int (запись в стек адреса возврата и т.п.)
      }
#ifdef Z80_DBG
      debug_events(&cpu);
#endif
      if (spectranet_irq_instruction_trace_active &&
          spectranet_irq_instruction_trace_count < 128) {
         const unsigned trace_pc = cpu.pc & 0xFFFF;
         const unsigned char trace_op = cpu.MemIf->rm(trace_pc);
         const unsigned char trace_op2 = cpu.MemIf->rm((trace_pc + 1) & 0xFFFF);
         const unsigned trace_sp = cpu.sp & 0xFFFF;
         const unsigned char stack_lo = cpu.MemIf->rm(trace_sp);
         const unsigned char stack_hi = cpu.MemIf->rm((trace_sp + 1) & 0xFFFF);
         printf("Spectranet: IRQ CODE #%03u PC=%04X OP=%02X %02X AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X STACK=%02X%02X IFF1=%u IFF2=%u IM=%u\n",
            ++spectranet_irq_instruction_trace_count, trace_pc, trace_op,
            trace_op2, cpu.af, cpu.bc, cpu.de, cpu.hl, cpu.ix, cpu.iy,
            trace_sp, stack_hi, stack_lo, cpu.iff1, cpu.iff2, cpu.im);
         fflush(stdout);
         if (spectranet_irq_instruction_trace_count >= 128)
            spectranet_irq_instruction_trace_active = false;
      }
      step();

      if (!cpu.int_pend)
          break;
/*
      if (cpu.halted)
          break;
*/
   }
   cpu.int_pend = false;
   cpu.eipos = -1U;

   while (cpu.t < conf.frame)
   {
      // The W5100 /INT line is independent of the ULA's short frame pulse.
      // Sample it throughout the frame so a pending network interrupt is
      // delivered even after the ULA interrupt window has ended.
      const bool spectranet_int = spectranet_irq_pending();
      // A frame interrupt may become pending while executing the body
      // of a frame, after the short ULA INT window. Preserve it so HALT
      // instructions used by firmware timing loops wake on the next frame.
      if ((cpu.int_pend || spectranet_int) && cpu.iff1 && cpu.t != cpu.eipos &&
          !((conf.mem_model == MM_ATM710 || conf.mem_model == MM_ATM3) &&
              !(comp.pFF77 & 0x20)))
      {
         const unsigned char int_vector = cpu.IntVec();
         if (spectranet_int && spectranet_irq_trace_count < 64) {
            const unsigned pc_before = cpu.pc & 0xFFFF;
            const unsigned sp_before = cpu.sp & 0xFFFF;
            unsigned target = 0x0038;
            unsigned table = 0;
            unsigned char table_lo = 0, table_hi = 0;
            if (cpu.im >= 2) {
               table = (((unsigned)cpu.i << 8) | int_vector) & 0xFFFF;
               table_lo = cpu.MemIf->rm(table);
               table_hi = cpu.MemIf->rm((table + 1) & 0xFFFF);
               target = (unsigned)table_lo | ((unsigned)table_hi << 8);
            }
            printf("Spectranet: IRQ TRACE #%02u PC=%04X SP=%04X I=%02X IM=%u VEC=%02X TABLE=%04X ENTRY=%02X%02X TARGET=%04X\n",
               ++spectranet_irq_trace_count, pc_before, sp_before, cpu.i,
               cpu.im, int_vector, table, table_hi, table_lo, target);
            fflush(stdout);
         }
         if (spectranet_int && !spectranet_irq_instruction_trace_active)
            spectranet_irq_instruction_trace_active = true;
         handle_int(&cpu, int_vector);
      }
#ifdef Z80_DBG
      debug_events(&cpu);
#endif
/*
      if (cpu.halted)
      {
         //cpu.t += 4, cpu.r = (cpu.r & 0x80) + ((cpu.r+1) & 0x7F); continue;
         unsigned st = (conf.frame-cpu.t-1)/4+1;
         cpu.t += 4*st;
         cpu.r_low += st;
         break;
      }
*/
      if (spectranet_irq_instruction_trace_active &&
          spectranet_irq_instruction_trace_count < 128) {
         const unsigned trace_pc = cpu.pc & 0xFFFF;
         const unsigned char trace_op = cpu.MemIf->rm(trace_pc);
         const unsigned char trace_op2 = cpu.MemIf->rm((trace_pc + 1) & 0xFFFF);
         const unsigned trace_sp = cpu.sp & 0xFFFF;
         const unsigned char stack_lo = cpu.MemIf->rm(trace_sp);
         const unsigned char stack_hi = cpu.MemIf->rm((trace_sp + 1) & 0xFFFF);
         printf("Spectranet: IRQ CODE #%03u PC=%04X OP=%02X %02X AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X STACK=%02X%02X IFF1=%u IFF2=%u IM=%u\n",
            ++spectranet_irq_instruction_trace_count, trace_pc, trace_op,
            trace_op2, cpu.af, cpu.bc, cpu.de, cpu.hl, cpu.ix, cpu.iy,
            trace_sp, stack_hi, stack_lo, cpu.iff1, cpu.iff2, cpu.im);
         fflush(stdout);
         if (spectranet_irq_instruction_trace_count >= 128)
            spectranet_irq_instruction_trace_active = false;
      }
      step();

      if(comp.pBE)
      {
          if(comp.pBE == 1)
          {
              cpu.nmi_in_progress = false;
              set_banks();
          }
          comp.pBE--;
      }

      if(nmi_pending)
      {
         if((conf.mem_model == MM_PROFSCORP || conf.mem_model == MM_SCORP))
         {
             nmi_pending--;
             if(cpu.pc >= 0x4000)
             {
    //             ((void)0);
                 ::m_nmi(RM_DOS);
                 nmi_pending = 0;
             }
         }
      }
   }
}
