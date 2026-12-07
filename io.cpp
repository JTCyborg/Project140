#include "std.h"

#include "emul.h"
#include "funcs.h"
#include "vars.h"
#include "draw.h"
#include "memory.h"
#include "atm.h"
#include "profi.h"
#include "sndrender/sndcounter.h"
#include "sound.h"
#include "gs.h"
#include "sdcard.h"
#include "zc.h"
#include "tape.h"
#include "upd765.h"
#include "vga_adapter.h"
#include "divmmc.h"
#include "spectranet.h"
#include "i486/spectrum_zxbus.h"
#include "z80asm.h"


static volatile LONG g_portEfLock = 0;
static volatile LONG g_portEfInitialized = 0;
static volatile LONG g_portEfEnabled[2] = { 0, 0 };
static char g_portEfPaths[2][MAX_PATH] = { "", "" };
static volatile LONG g_instructionLogEnabled[2] = { 0, 0 };
static volatile LONG g_instructionLogTicks = 1;
static char g_instructionLogPaths[2][MAX_PATH] = { "", "" };
static FILE *g_instructionLogFiles[2] = { nullptr, nullptr };
static char g_instructionLogOpenPaths[2][MAX_PATH] = { "", "" };

static void port_ef_lock()
{
    while (InterlockedCompareExchange(&g_portEfLock, 1, 0) != 0)
        Sleep(0);
}

static void port_ef_unlock()
{
    InterlockedExchange(&g_portEfLock, 0);
}

static void port_ef_build_path(char *target, unsigned target_size,
    const char *source_file, const char *log_name)
{
    char directory[MAX_PATH] = "";
    if (source_file && source_file[0])
    {
        const char *slash = strrchr(source_file, '\\');
        const char *forward_slash = strrchr(source_file, '/');
        if (!slash || (forward_slash && forward_slash > slash))
            slash = forward_slash;
        if (slash)
        {
            size_t length = size_t(slash - source_file) + 1;
            if (length < sizeof(directory))
            {
                memcpy(directory, source_file, length);
                directory[length] = 0;
            }
        }
    }

    if (!directory[0])
    {
        DWORD length = GetCurrentDirectoryA(sizeof(directory), directory);
        if (!length || length >= sizeof(directory))
            strcpy(directory, ".");
        size_t length2 = strlen(directory);
        if (length2 && directory[length2 - 1] != '\\' &&
            directory[length2 - 1] != '/')
            strcat(directory, "\\");
    }

    _snprintf(target, target_size, "%s%s", directory, log_name);
    target[target_size - 1] = 0;
}

void instruction_log_initialize() { port_ef_log_initialize(); port_ef_lock(); if (!g_instructionLogPaths[0][0]) { port_ef_build_path(g_instructionLogPaths[0],sizeof(g_instructionLogPaths[0]),comp.fdd[0].name,"spectrum_trace.log"); port_ef_build_path(g_instructionLogPaths[1],sizeof(g_instructionLogPaths[1]),comp.fdd[0].name,"neogs_trace.log"); } port_ef_unlock(); }
void instruction_log_set_enabled(unsigned n,bool e) { if(n<2) InterlockedExchange(&g_instructionLogEnabled[n],e?1:0); }
bool instruction_log_is_enabled(unsigned n) { return n<2 && InterlockedCompareExchange(&g_instructionLogEnabled[n],1,1)!=0; }
void instruction_log_set_ticks(bool e) { InterlockedExchange(&g_instructionLogTicks,e?1:0); }
bool instruction_log_get_ticks() { return InterlockedCompareExchange(&g_instructionLogTicks,1,1)!=0; }
void instruction_log_get_path(unsigned n,char *b,unsigned z) { if(!b||!z)return; b[0]=0; if(n>=2)return; instruction_log_initialize(); port_ef_lock(); strncpy(b,g_instructionLogPaths[n],z-1); b[z-1]=0; port_ef_unlock(); }
void instruction_log_set_path(unsigned n,const char *p) { if(n>=2||!p||!p[0])return; instruction_log_initialize(); port_ef_lock(); if(g_instructionLogFiles[n]){fclose(g_instructionLogFiles[n]);g_instructionLogFiles[n]=nullptr;} g_instructionLogOpenPaths[n][0]=0; strncpy(g_instructionLogPaths[n],p,sizeof(g_instructionLogPaths[n])-1); g_instructionLogPaths[n][sizeof(g_instructionLogPaths[n])-1]=0; port_ef_unlock(); }
void instruction_log_clear(unsigned n) { if(n>=2)return; char p[MAX_PATH]; instruction_log_get_path(n,p,sizeof(p)); FILE *f=fopen(p,"wb"); if(f)fclose(f); }
void instruction_log_before(Z80 *c,unsigned n,unsigned __int64 t) { if(!c||n>=2||!instruction_log_is_enabled(n))return; unsigned a=c->pc&0xffff; unsigned char b[16]; for(unsigned i=0;i<16;i++)b[i]=c->DirectRm((a+i)&0xffff); const unsigned char *e=disasm(b,a,0); unsigned l=(unsigned)(e-b); if(!l||l>16)return; char ins[64]; strncpy(ins,asmbuf,sizeof(ins)-1); ins[sizeof(ins)-1]=0; char p[MAX_PATH]; instruction_log_get_path(n,p,sizeof(p)); if(!p[0])return; port_ef_lock(); if(!g_instructionLogFiles[n] || strcmp(g_instructionLogOpenPaths[n],p)!=0){ if(g_instructionLogFiles[n])fclose(g_instructionLogFiles[n]); g_instructionLogFiles[n]=fopen(p,"ab"); strncpy(g_instructionLogOpenPaths[n],p,sizeof(g_instructionLogOpenPaths[n])-1); g_instructionLogOpenPaths[n][sizeof(g_instructionLogOpenPaths[n])-1]=0; } FILE *f=g_instructionLogFiles[n]; if(f){ if(instruction_log_get_ticks())fprintf(f,"%I64u %04X %s\r\n",t,a,ins); else fprintf(f,"%04X %s\r\n",a,ins); } port_ef_unlock(); }

void port_ef_log_set_default_from_file(const char *source_file)
{
    char main_path[MAX_PATH], gs_path[MAX_PATH];
    port_ef_build_path(main_path, sizeof(main_path), source_file, "spectrum_out.txt");
    port_ef_build_path(gs_path, sizeof(gs_path), source_file, "neogs_out.txt");

    port_ef_lock();
    strcpy(g_portEfPaths[0], main_path);
    strcpy(g_portEfPaths[1], gs_path);
    port_ef_build_path(g_instructionLogPaths[0],sizeof(g_instructionLogPaths[0]),source_file,"spectrum_trace.log");
    port_ef_build_path(g_instructionLogPaths[1],sizeof(g_instructionLogPaths[1]),source_file,"neogs_trace.log");
    InterlockedExchange(&g_portEfInitialized, 1);
    port_ef_unlock();
}

void port_ef_log_initialize()
{
    if (InterlockedCompareExchange(&g_portEfInitialized, 1, 1))
        return;

    port_ef_lock();
    if (!InterlockedCompareExchange(&g_portEfInitialized, 1, 1))
    {
        const char *source_file = comp.fdd[0].name;
        port_ef_build_path(g_portEfPaths[0], sizeof(g_portEfPaths[0]),
            source_file, "spectrum_out.txt");
        port_ef_build_path(g_portEfPaths[1], sizeof(g_portEfPaths[1]),
            source_file, "neogs_out.txt");
        port_ef_build_path(g_instructionLogPaths[0],sizeof(g_instructionLogPaths[0]),source_file,"spectrum_trace.log");
        port_ef_build_path(g_instructionLogPaths[1],sizeof(g_instructionLogPaths[1]),source_file,"neogs_trace.log");
        InterlockedExchange(&g_portEfInitialized, 1);
    }
    port_ef_unlock();
}

void port_ef_log_set_enabled(unsigned cpu, bool enabled)
{
    if (cpu >= 2)
        return;

    InterlockedExchange(&g_portEfEnabled[cpu], enabled ? 1 : 0);
    if (!enabled)
        return;

    // Create the log immediately so its absence cannot be confused with
    // "no OUT #EF bytes have been emitted yet".
    char path[MAX_PATH];
    port_ef_log_get_path(cpu, path, sizeof(path));
    if (!path[0])
        return;

    FILE *f = fopen(path, "ab");
    if (f)
    {
        static const char marker[] = "[Port EF logging enabled]\\r\\n";
        fwrite(marker, 1, sizeof(marker) - 1, f);
        fclose(f);
    }
}

bool port_ef_log_is_enabled(unsigned cpu)
{
    return cpu < 2 && InterlockedCompareExchange(&g_portEfEnabled[cpu], 1, 1) != 0;
}

void port_ef_log_get_path(unsigned cpu, char *buffer, unsigned buffer_size)
{
    if (!buffer || !buffer_size)
        return;
    buffer[0] = 0;
    if (cpu >= 2)
        return;

    port_ef_log_initialize();
    port_ef_lock();
    strncpy(buffer, g_portEfPaths[cpu], buffer_size - 1);
    buffer[buffer_size - 1] = 0;
    port_ef_unlock();
}

void port_ef_log_set_path(unsigned cpu, const char *path)
{
    if (cpu >= 2 || !path || !path[0])
        return;
    port_ef_log_initialize();
    port_ef_lock();
    strncpy(g_portEfPaths[cpu], path, sizeof(g_portEfPaths[cpu]) - 1);
    g_portEfPaths[cpu][sizeof(g_portEfPaths[cpu]) - 1] = 0;
    port_ef_unlock();
}

void log_port_ef(unsigned char val, unsigned cpu)
{
    if (cpu >= 2 || !port_ef_log_is_enabled(cpu))
        return;

    char path[MAX_PATH];
    port_ef_log_get_path(cpu, path, sizeof(path));
    if (!path[0])
        return;

    FILE *f = fopen(path, "ab");
    if (f)
    {
        fputc(val, f);
        fclose(f);
    }
}

void out(unsigned port, unsigned char val)
{
   port &= 0xFFFF;
   if (spectranet_port_write(port, val)) return;
   if ((port & 0xFF) == 0xEF)
       log_port_ef(val, 0);

   if (conf.mem_model == MM_ATM710 && spectrum_zxbus_port_write(port, val)) return;
   if (isa_vga_adapter_port_write(port, val)) return;
   if ((port & 0xFF) == 0xE3 && divmmc_enabled()) {
       divmmc_write_control(val); return;
   }
   if ((port & 0xFF) == 0xE7 && divmmc_enabled()) {
       divmmc_sd_select(val, cpu.pc); return;
   }
   if ((port & 0xFF) == 0xEB && divmmc_enabled()) {
       divmmc_sd_write(val, cpu.pc); return;
   }
   u8 p1 = (port & 0xFF);
   brk_port_out = port; brk_port_val = val;

   // Â íà÷àëå äåøèôðàöèÿ ïîðòîâ ïî ïîëíûì 8áèò

   if(conf.ula_plus)
   {
       if(port == 0xBF3B)
       {
           comp.ula_plus_group = val >> 6;
           if(comp.ula_plus_group == 0)
           {
               comp.ula_plus_pal_idx = val & 0x3F;
           }
           return;
       }

       if(port == 0xFF3B)
       {
           if(comp.ula_plus_group == 0)
           {
               comp.comp_pal[comp.ula_plus_pal_idx] = val;
               temp.comp_pal_changed = 1;
               return;
           }

           if(comp.ula_plus_group == 1)
           {
               bool en = (val & 1) != 0;
               if(comp.ula_plus_en != en)
               {
                   comp.ula_plus_en = en;
                   if(comp.ula_plus_en)
                   {
                       temp.rflags |= RF_COMPPAL | RF_PALB;
                   }
                   else
                   {
                       temp.rflags &= unsigned(~(RF_COMPPAL | RF_PALB));
                   }
                   video_color_tables();
                   temp.comp_pal_changed = 1;
               }
               return;
           }
           return;
       }
   }

   #ifdef MOD_GS
   // 10111011 | BB
   // 10110011 | B3
   // 00110011 | 33
   if ((port & 0xFF) == 0x33 && conf.gs_type) // 33
   {
       out_gs(p1, val);
       return;
   }
   if ((port & 0xF7) == 0xB3 && conf.gs_type) // BB, B3
   {
       out_gs(p1, val);
       return;
   }
   #endif

   // z-controller
   if (conf.zc && (port & 0xFF) == 0x57)
   {
       Zc.Wr(port, val);
       return;
   }

   // divide íà nemo ïîðòàõ
   if(conf.ide_scheme == IDE_NEMO_DIVIDE)
   {
       if((port & 0x1E) == 0x10) // rrr1000x
       {
           if((port & 0xFF) == 0x11)
           {
               comp.ide_write = val;
               comp.ide_hi_byte_w = 0;
               comp.ide_hi_byte_w1 = 1;
               return;
           }

           if((port & 0xFE) == 0x10)
           {
               comp.ide_hi_byte_w ^= 1;

               if(comp.ide_hi_byte_w1) // Áûëà çàïèñü â ïîðò 0x11 (ñòàðøèé áàéò óæå çàïîìíåí)
               {
                   comp.ide_hi_byte_w1 = 0;
               }
               else
               {
                   if(comp.ide_hi_byte_w) // Çàïîìèíàåì ìëàäøèé áàéò
                   {
                       comp.ide_write = val;
                       return;
                   }
                   else // Ìåíÿåì ñòàðøèé è ìëàäøèé áàéòû ìåñòàìè (êàê ýòîãî îæèäàåò write_hdd_5)
                   {
                       u8 tmp = comp.ide_write;
                       comp.ide_write = val;
                       val = tmp;
                   }
               }
           }
           else
           {
               comp.ide_hi_byte_w = 0;
           }
           goto write_hdd_5;
       }
       else if((port & 0xFF) == 0xC8)
       {
           return hdd.write(8, val);
       }
   }

   if(conf.mem_model == MM_ATM3)
   {
       // Ïîðò ðàñøèðåíèé ÀÒÌ3
       if((port & 0xFF) == 0xBF)
       {
           if((comp.pBF ^ val) & comp.pBF & 8) // D3: 1->0
               nmi_pending  = 1;
           comp.pBF = val;
           set_banks();
           return;
       }

       // Ïîðò ðàçáëîêèðîâêè RAM0 ÀÒÌ3
       if((port & 0xFF) == 0xBE)
       {
           comp.pBE = 2; // ñ÷åò÷èê äëÿ âûõîäà èç nmi
           return;
       }
   }

   if (comp.flags & CF_DOSPORTS)
   {
      if(conf.mem_model == MM_ATM3 && (p1 & 0x1F) == 0x0F && (((p1 >> 5) - 1) < 5))
      {
          // 2F = 001|01111b
          // 4F = 010|01111b
          // 6F = 011|01111b
          // 8F = 100|01111b
          // AF = 101|01111b
          comp.wd_shadow[(p1 >> 5) - 1] = val;
      }

      if (conf.ide_scheme == IDE_ATM && (port & 0x1F) == 0x0F)
      {
         if (port & 0x100) { comp.ide_write = val; return; }
      write_hdd_5:
         port >>= 5;
      write_hdd:
         port &= 7;
         if (port)
             hdd.write(port, val);
         else
             hdd.write_data(unsigned(val | (comp.ide_write << 8)));
         return;
      }

      if ((port & 0x18A3) == (0xFFFE & 0x18A3))
      { // SMUC
         if (conf.smuc)
         {
            if ((port & 0xA044) == (0xDFBA & 0xA044))
            { // clock
               if (comp.pFFBA & 0x80)
                   cmos_write(val);
               else
                   comp.cmos_addr = val;
               return;
            }
            if ((port & 0xA044) == (0xFFBA & 0xA044))
            { // SMUC system port
               if ((val & 1) && (conf.ide_scheme == IDE_SMUC))
                   hdd.reset();
               comp.nvram.write(val);
               comp.pFFBA = val;
               return;
            }
            if ((port & 0xA044) == (0x7FBA & 0xA044))
            {
                comp.p7FBA = val;
                return;
            }
         }
         if ((port & 0x8044) == (0xFFBE & 0x8044) && conf.ide_scheme == IDE_SMUC)
         { // FFBE, FEBE
            if(comp.pFFBA & 0x80)
            {
                if(!(port & 0x100))
                    hdd.write(8, val); // control register
                return;
            }

            if (!(port & 0x2000))
            {
                comp.ide_write = val;
                return;
            }
            port >>= 8;
                goto write_hdd;
         }
      }

      if (conf.mem_model == MM_ATM710 || conf.mem_model == MM_ATM3)
      {
         if ((conf.mem_model == MM_ATM3) && ((port & 0x3FFF) == 0x37F7)) // x7f7 ATM3 4Mb memory manager
         {
             unsigned idx = ((comp.p7FFD & 0x10) >> 2) | ((port >> 14) & 3);
             comp.pFFF7[idx] = (comp.pFFF7[idx] & ~0x1FFU) | (val ^ 0xFF); // always ram
             set_banks();
             return;
         }

         if (p1 == 0x77) // xx77
         {
             set_atm_FF77(port, val);
             return;
         }

         u32 mask = (conf.mem_model == MM_ATM3) ? 0x3FFF : 0x00FF;
         if ((port & mask) == (0x3FF7 & mask)) // xff7
         {
             comp.pFFF7[((comp.p7FFD & 0x10) >> 2) | ((port >> 14) & 3)] = unsigned(((val & 0xC0) << 2) | (val & 0x3F)) ^ 0x33FU;
             set_banks();
             return;
         }

         if ((p1 & 0x9F) == 0x9F && !(comp.aFF77 & 0x4000))
             atm_writepal(val); // don't return - write to TR-DOS system port
      }

      if(conf.mem_model == MM_PROFI)
      {
          if((comp.p7FFD & 0x10) && (comp.pDFFD & 0x20)) // modified ports
          {
              // BDI ports
              if((p1 & 0x9F) == 0x83) // WD93 ports
              {
                  comp.wd.out((p1 & 0x60) | 0x1F, val);
                  return;
              }

              if((p1 & 0xE3) == 0x23) // port FF
              {
                  comp.wd.out(0xFF, val);
                  return;
              }

              // RTC
              if((port & 0x9F) == 0x9F && conf.cmos)
              {
                if(port & 0x20)
                {
                    comp.cmos_addr = val;
                    return;
                }
                cmos_write(val);
                return;
              }

              // IDE (AB=10101011, CB=11001011, EB=11101011)
              if ((p1 & 0x9F) == 0x8B && (conf.ide_scheme == IDE_PROFI))
              {
                  if(p1 & 0x40)
                  {    // cs1
                      if (!(p1 & 0x20))
                      {
                          comp.ide_write = val;
                          return;
                      }
                      port >>= 8;
                      goto write_hdd;
                  }

                  // cs3
                  if(p1 & 0x20)
                  {
                      if(((port>>8) & 7) == 6)
                          hdd.write(8, val);
                      return;
                  }
              }
          }
          else
          {
              // BDI ports
              if((p1 & 0x83) == 0x03)  // WD93 ports 1F, 3F, 5F, 7F
              {
                  comp.wd.out((p1 & 0x60) | 0x1F,val);
                  return;
              }

              if((p1 & 0xE3) == ((comp.pDFFD & 0x20) ? 0xA3 : 0xE3)) // port FF
              {
                  comp.wd.out(0xFF,val);
                  return;
              }
          }
      } // profi

      if(conf.mem_model == MM_QUORUM /* && !(comp.p00 & Q_TR_DOS)*/) // cpm ports
      {
          if((p1 & 0xFC) == 0x80) // 80, 81, 82, 83
          {
              p1 = u8(((p1 & 3) << 5) | 0x1F);

              comp.wd.out(p1, val);
              return;
          }

          if(p1 == 0x85) // 85
          {
//            01 -> 00 A
//            10 -> 01 B
//            00 -> 11 D (unused)
//            11 -> 11 D (unused)
              static const u8 drv_decode[] = { 3, 0, 1, 3 };
              u8 drv = drv_decode[val & 3];
              comp.wd.out(0xFF, ((val & ~3) ^ 0x10) | 0xCC | 8 | drv);
              return;
          }
      } // quorum
      else if ((p1 & 0x1F) == 0x1F) // 1F, 3F, 5F, 7F, FF
      {
          comp.wd.out(p1, val);
          return;
      }
      // don't return - out to port #FE works in trdos!
   }
   else // íå dos
   {
       if((p1 == 0x3F) && (conf.sound.ay_scheme == AY_SCHEME_FULLER)) // fuller AY register select
       {
           ay[0].select(val);
           return;
       }
       if((p1 == 0x5F) && (conf.sound.ay_scheme == AY_SCHEME_FULLER)) // fuller AY data
       {
           ay[0].write(temp.sndblock ? 0 : cpu.t, val);
           return;
       }

         if(((port & 0xA3) == 0xA3) && (conf.ide_scheme == IDE_DIVIDE))
         {
             if((port & 0xFF) == 0xA3)
             {
                 comp.ide_hi_byte_w ^= 1;
                 if(comp.ide_hi_byte_w)
                 {
                     comp.ide_write = val;
                     return;
                 }
                 u8 tmp = comp.ide_write;
                 comp.ide_write = val;
                 val = tmp;
             }
             else
             {
                 comp.ide_hi_byte_w = 0;
             }
             port >>= 2;
             goto write_hdd;
         }

         if ((unsigned char)port == 0x1F && conf.sound.ay_scheme == AY_SCHEME_POS)
         {
             comp.active_ay = val & 1;
             return;
         }

         if (!(port & 6) && (conf.ide_scheme == IDE_NEMO || conf.ide_scheme == IDE_NEMO_A8))
         {
             unsigned hi_byte = (conf.ide_scheme == IDE_NEMO)? (port & 1) : (port & 0x100);
             if (hi_byte)
             {
                 comp.ide_write = val;
                 return;
             }
             if ((port & 0x18) == 0x08)
             {
                 if ((port & 0xE0) == 0xC0)
                     hdd.write(8, val);
                 return;
             } // CS1=0,CS0=1,reg=6
             if ((port & 0x18) != 0x10)
                 return; // invalid CS0,CS1
             goto write_hdd_5;
         }
   }

   if((port & 0xFF) == 0x00 && conf.mem_model == MM_QUORUM)
   {
       comp.p00 = val;
       set_banks();
       return;
   }

   #ifdef MOD_VID_VD
   if ((unsigned char)port == 0xDF)
   {
       comp.pVD = val;
       comp.vdbase = (comp.pVD & 4)? vdmem[comp.pVD & 3] : 0;
       return;
   }
   #endif

   // port #FE
   bool pFE;

   // scorp  xx1xxx10 /dos=1 (sc16 green)
   if((conf.mem_model == MM_SCORP || conf.mem_model == MM_PROFSCORP))
       pFE = ((port & 0x23) == (0xFE & 0x23)) && !(comp.flags & CF_DOSPORTS);
   else if(conf.mem_model == MM_QUORUM) // 1xx11xx0
       pFE = ((port & 0x99) == (0xFE & 0x99));
   else // others xxxxxxx0
       pFE = !(port & 1);

   if (pFE)
   {
//[vv]      assert(!(val & 0x08));

      spkr_dig = (val & 0x10) ? conf.sound.beeper_vol : 0;
      mic_dig = (val & 0x08) ? conf.sound.micout_vol : 0;

      // speaker & mic
      if ((comp.pFE ^ val) & 0x18)
      {
//          __debugbreak();
          flush_dig_snd();
      }


      unsigned char new_border = (val & 7);
      if (conf.mem_model == MM_ATM710 || conf.mem_model == MM_ATM3 || conf.mem_model == MM_ATM450)
          new_border |= ((port & 8) ^ 8); // port F6, bright border
      if (comp.border_attr ^ new_border)
          update_screen();
      comp.border_attr = new_border;

      if (conf.mem_model == MM_ATM450)
          set_atm_aFE((unsigned char)port);

      if (conf.mem_model == MM_PROFI)
      {
        if(!(port & 0x80) && (comp.pDFFD & 0x80))
        {
          profi_writepal(u8(~(port >> 8)));
        }
      }

      comp.pFE = val;
      // do not return! intro to navy seals (by rst7) uses out #FC for to both FE and 7FFD
   }

   // #xD
   if (!(port & 2))
   {

      if (conf.sound.covoxDD && (unsigned char)port == 0xDD)
      { // port DD - covox
//         __debugbreak();
         flush_dig_snd();
         covDD_vol = val*conf.sound.covoxDD_vol/0x100;
         return;
      }

      if (!(port & 0x8000)) // zx128 port
      {
         // 0001xxxxxxxxxx0x (bcig4) // 1FFD
         // 0010xxxxxxxxxx0x (bcig4) // 2FFD
         // 0011xxxxxxxxxx0x (bcig4) // 3FFD
          if((port & (3 << 14)) == 0 && conf.mem_model == MM_PLUS3)
          {
              unsigned Idx = (port >> 12) & 3;
              switch(Idx)
              {
              case 1: // 1FFD
                  goto set1FFD;
              case 3: // 3FFD
                  Upd765.out(val);
                  return;
              }
          }

         if ((port & 0xC003) == (0x1FFD & 0xC003) && conf.mem_model == MM_KAY)
             goto set1FFD;

         // 00xxxxxxxx1xxx01 (sc16 green)
         if ((port & 0xC023) == (0x1FFD & 0xC023) && (conf.mem_model == MM_SCORP || conf.mem_model == MM_PROFSCORP))
         {
set1FFD:
            comp.p1FFD = val;
            set_banks();
            return;
         }

         // gmx
         if(port == 0x7EFD && conf.mem_model == MM_PROFSCORP)
         {
            comp.p7EFD = val;
            set_banks();
            return;
         }

         if (conf.mem_model == MM_ATM450 && (port & 0x8202) == (0x7DFD & 0x8202))
         {
             atm_writepal(val);
             return;
         }

         // if (conf.mem_model == MM_ATM710 && (port & 0x8202) != (0x7FFD & 0x8202)) return; // strict 7FFD decoding on ATM-2

         // 01xxxxxxxx1xxx01 (sc16 green)
         if ((port & 0xC023) != (0x7FFD & 0xC023) && (conf.mem_model == MM_SCORP || conf.mem_model == MM_PROFSCORP))
             return;
         // 0xxxxxxxxxx11x0x
         if ((port & 0x801A) != (0x7FFD & 0x801A) && (conf.mem_model == MM_QUORUM))
             return;

         // 7FFD
         if (comp.p7FFD & 0x20)
         { // 48k lock
            // #EFF7.2 forces lock
            if ((comp.pEFF7 & EFF7_LOCKMEM) && conf.mem_model == MM_PENTAGON && conf.ramsize == 1024)
                return;

            // if not pentagon-1024 or profi with #DFFD.4 set, apply lock
            if (!((conf.ramsize == 1024 && conf.mem_model == MM_PENTAGON) ||
                  (conf.mem_model == MM_PROFI && (comp.pDFFD & 0x10)))) // molodcov_alex
                return;
         }

         

         if ((comp.p7FFD ^ val) & 0x08)
             update_screen();

         comp.p7FFD = val;
         set_banks();

         
         return;
      }

      // xx0xxxxxxxxxxx0x (3.2) [vv]
      if ((port & 0x2002) == (0xDFFD & 0x2002) && conf.mem_model == MM_PROFI)
      {
          comp.pDFFD = val;
          set_banks();
          return;
      }

      if (conf.mem_model == MM_ATM450 && (port & 0x8202) == (0xFDFD & 0x8202))
      {
          comp.pFDFD = val;
          set_banks();
          return;
      }

      // 1x0xxxxxxxx11x0x
      if ((port & 0xA01A) == (0x80FD & 0xA01A) && conf.mem_model == MM_QUORUM)
      {
          comp.p80FD = val;
          set_banks();
          return;
      }

      if ((port & 0xC0FF) == 0xC0FD && conf.sound.ay_scheme >= AY_SCHEME_SINGLE)
      { // A15=A14=1, FxFD - AY select register
         if ((conf.sound.ay_scheme == AY_SCHEME_CHRV) && ((val & 0xF8) == 0xF8)) //Alone Coder
         {
             if (conf.sound.ay_chip == (SNDCHIP::CHIP_YM2203))
             {
                 fmsoundon0 = val & 4;
                 tfmstatuson0 = val & 2;
             } //Alone Coder 0.36.6
             comp.active_ay = val & 1;
         };
         unsigned n_ay = (conf.sound.ay_scheme == AY_SCHEME_QUADRO)? (port >> 12) & 1 : comp.active_ay;
         ay[n_ay].select(val);
         return;
      }

      if ((port & 0xC000)==0x8000 && conf.sound.ay_scheme >= AY_SCHEME_SINGLE)
      {  // BFFD - AY data register
         unsigned n_ay = (conf.sound.ay_scheme == AY_SCHEME_QUADRO)? (port >> 12) & 1 : comp.active_ay;
         ay[n_ay].write(temp.sndblock? 0 : cpu.t, val);
         if (conf.input.mouse == 2 && ay[n_ay].get_activereg() == 14)
             input.aymouse_wr(val);
         return;
      }
      return;
   }

   if (conf.sound.sd && (port & 0xAF) == 0x0F)
   { // soundrive
//      __debugbreak();
      if ((unsigned char)port == 0x0F) comp.p0F = val;
      if ((unsigned char)port == 0x1F) comp.p1F = val;
      if ((unsigned char)port == 0x4F) comp.p4F = val;
      if ((unsigned char)port == 0x5F) comp.p5F = val;
      flush_dig_snd();
      sd_l = (conf.sound.sd_vol * (comp.p0F+comp.p1F)) >> 8;
      sd_r = (conf.sound.sd_vol * (comp.p4F+comp.p5F)) >> 8;
      return;
   }
   if (conf.sound.covoxFB && !(port & 4))
   { // port FB - covox
//      __debugbreak();
      flush_dig_snd();
      covFB_vol = val*conf.sound.covoxFB_vol/0x100;
      return;
   }

   if (conf.sound.saa1099 && ((port & 0xFF) == 0xFF)) // saa1099
   {
       if(port & 0x100)
           Saa1099.WrCtl(val);
       else
           Saa1099.WrData(temp.sndblock? 0 : cpu.t, val);
       return;
   }

   if (port == 0xEFF7 && conf.mem_model == MM_PENTAGON)
   {
      unsigned char oldpEFF7 = comp.pEFF7; //Alone Coder 0.36.4
      comp.pEFF7 = (comp.pEFF7 & conf.EFF7_mask) | (val & ~conf.EFF7_mask);
      comp.pEFF7 |= EFF7_GIGASCREEN; // [vv] disable turbo
//    if ((comp.pEFF7 ^ oldpEFF7) & EFF7_GIGASCREEN) {
//      conf.frame = frametime;
//      if ((conf.mem_model == MM_PENTAGON)&&(comp.pEFF7 & EFF7_GIGASCREEN))conf.frame = 71680;
//      apply_sound();
//    } //Alone Coder removed 0.37.1

      if (!(comp.pEFF7 & EFF7_4BPP))
      {
          temp.offset_vscroll = 0;
          temp.offset_vscroll_prev = 0;
          temp.offset_hscroll = 0;
          temp.offset_hscroll_prev = 0;
      }

      if ((comp.pEFF7 ^ oldpEFF7) & (EFF7_ROCACHE | EFF7_LOCKMEM))
          set_banks(); //Alone Coder 0.36.4
      return;
   }
   if (conf.cmos && (((comp.pEFF7 & EFF7_CMOS) && conf.mem_model == MM_PENTAGON) || conf.mem_model == MM_ATM3))
   {
      unsigned mask = (conf.mem_model == MM_ATM3 && (comp.flags & CF_DOSPORTS)) ? ~0x100U : 0xFFFF;

      if (port == (0xDFF7 & mask))
      {
          comp.cmos_addr = val;
          return;
      }
      if (port == (0xBFF7 & mask))
      {
          cmos_write(val);
          return;
      }
   }
   if ((port & 0xF8FF) == 0xF8EF && modem.open_port)
       modem.write((port >> 8) & 7, val);
}

__inline unsigned char in1(unsigned port)
{
   port &= 0xFFFF;
   brk_port_in = port;

   unsigned char vga_value = 0xFF;
   if (conf.mem_model == MM_ATM710 && (port & 0xFF) >= 0x40 && (port & 0xFF) <= 0x4D)
   {
      const bool zxbus_handled = spectrum_zxbus_port_read(port, vga_value);
      FILE *trace = fopen("C:\\Temp\\Project131_zxbus_io_trace.txt", "a");
      if (trace)
      {
         fprintf(trace, "IN1 port=%04X model=%d handled=%d value=%02X\r\n",
            port, (int)conf.mem_model, zxbus_handled ? 1 : 0, vga_value);
         fclose(trace);
      }
      if (zxbus_handled) return vga_value;
   }
   if (isa_vga_adapter_port_read(port, vga_value)) return vga_value;
   if ((port & 0xFF) == 0xE7 && divmmc_enabled())
       return 0xFF;
   if ((port & 0xFF) == 0xEB && divmmc_enabled())
       return divmmc_sd_read(cpu.pc);

   u8 p1 = (port & 0xFF);

/*
   if((port & 0xFF) == 0xF0)
       __debugbreak();

   if((comp.flags & CF_DOSPORTS) && port == 0xFADF)
       __debugbreak();
*/

   // Â íà÷àëå äåøèôðàöèÿ ïîðòîâ ïî ïîëíûì 8áèò

   if(conf.ula_plus && port == 0xFF3B)
   {
       if(comp.ula_plus_group == 0)
       {
           return comp.comp_pal[comp.ula_plus_pal_idx];
       }

       if(comp.ula_plus_group == 1)
       {
           u8 val = comp.ula_plus_en ? 1 : 0;
           return val;
       }
       return 0xFF;
   }

   // ngs
   #ifdef MOD_GS
   if ((port & 0xF7) == 0xB3 && conf.gs_type)
       return in_gs(p1);
   #endif

   // z-controller
   if (conf.zc && (port & 0xDF) == 0x57)
       return Zc.Rd(port);

   if(conf.mem_model == MM_ATM3)
   {
       // Ïîðò ðàñøèðåíèé ÀÒÌ3
       if((port & 0xFF) == 0xBF)
           return comp.pBF;

       if((port & 0xFF) == 0xBE)
       {
           u8 port_hi = (port >> 8) & 0xFF;
           if((port_hi & ~7) == 0) // ×òåíèå íå èíâåðòèðîâàííîãî íîìåðà ñòðàíèöû
           {
               unsigned PgIdx = port_hi & 7;
               return (comp.pFFF7[PgIdx] & 0xFF) ^ 0xFF;
           }

           switch(port_hi)
           {
           case 0x8: // ram/rom
           {
               u8 RamRomMask = 0;
               for(unsigned i = 0; i < 8; i++)
                   RamRomMask |= ((comp.pFFF7[i] >> 8) & 1) << i;
               return ~RamRomMask;
           }
           case 0x9: //dos7ffd
           {
               u8 RamRomMask = 0;
               for(unsigned i = 0; i < 8; i++)
                   RamRomMask |= ((comp.pFFF7[i] >> 9) & 1) << i;
               return ~RamRomMask;
           }
           case 0xA: return comp.p7FFD;
//           case 0xB:;
           case 0xC: return  u8((((comp.aFF77 >> 14) & 1) << 7) |
                             (((comp.aFF77 >> 9) & 1) << 6) |
                             (((comp.aFF77 >> 8) & 1) << 5) |
                             ((comp.flags & CF_TRDOS) ? 0x10 : 0) |
                             (comp.pFF77 & 0xF));
           case 0xD: return atm_readpal();
           }
       }
   }

   // divide íà nemo ïîðòàõ
   if(conf.ide_scheme == IDE_NEMO_DIVIDE)
   {
       if(((port & 0x1E) == 0x10)) // rrr1000x
       {
           if((port & 0xFF) == 0x11)
           {
               comp.ide_hi_byte_r = 0;
               return comp.ide_read;
           }

           if((port & 0xFE) == 0x10)
           {
               comp.ide_hi_byte_r ^= 1;
               if(!comp.ide_hi_byte_r)
               {
                   return comp.ide_read;
               }
           }
           else
           {
               comp.ide_hi_byte_r = 0;
           }
           goto read_hdd_5;
       }
       else if((port & 0xFF) == 0xC8)
       {
        return hdd.read(8);
       }
   }

   // quorum additional keyboard port
   if((conf.mem_model == MM_QUORUM) && ((port & 0xFF) == 0x7E))
   {
      u8 val = input.read_quorum(u8(port >> 8));
      return val;
   }

   if (comp.flags & CF_DOSPORTS)
   {
      if(conf.mem_model == MM_ATM3 && (p1 & 0x1F) == 0x0F && (((p1 >> 5) - 1) < 5))
      {
          // 2F = 001|01111b
          // 4F = 010|01111b
          // 6F = 011|01111b
          // 8F = 100|01111b
          // AF = 101|01111b
          return comp.wd_shadow[(p1 >> 5) - 1];
      }

      if (conf.ide_scheme == IDE_ATM && (port & 0x1F) == 0x0F)
      {
         if (port & 0x100)
             return comp.ide_read;
      read_hdd_5:
         port >>= 5;
      read_hdd:
         port &= 7;
         if (port)
             return hdd.read(port);
         unsigned v = hdd.read_data();
         comp.ide_read = (unsigned char)(v >> 8);
         return (unsigned char)v;
      }

      if ((port & 0x18A3) == (0xFFFE & 0x18A3))
      { // SMUC
         if (conf.smuc)
         {
            if ((port & 0xA044) == (0xDFBA & 0xA044)) return cmos_read(); // clock
            if ((port & 0xA044) == (0xFFBA & 0xA044)) return comp.nvram.out; // SMUC system port
            if ((port & 0xA044) == (0x7FBA & 0xA044)) return comp.p7FBA | 0x3F;
            if ((port & 0xA044) == (0x5FBA & 0xA044)) return 0x3F;
            if ((port & 0xA044) == (0x5FBE & 0xA044)) return 0x57;
            if ((port & 0xA044) == (0x7FBE & 0xA044)) return 0x57;
         }
         if ((port & 0x8044) == (0xFFBE & 0x8044) && conf.ide_scheme == IDE_SMUC)
         { // FFBE, FEBE
            if(comp.pFFBA & 0x80)
            {
                if(!(port & 0x100))
                    return hdd.read(8); // alternate status
                return 0xFF; // obsolete register
            }

            if (!(port & 0x2000))
                return comp.ide_read;
            port >>= 8;
            goto read_hdd;
         }
      }

      if (conf.mem_model == MM_PROFI) // molodcov_alex
      {
          if((comp.p7FFD & 0x10) && (comp.pDFFD & 0x20))
          { // modified ports
            // BDI ports
            if((p1 & 0x9F) == 0x83)
                return comp.wd.in((p1 & 0x60) | 0x1F);  // WD93 ports (1F, 3F, 7F)
            if((p1 & 0xE3) == 0x23)
                return comp.wd.in(0xFF);                // port FF

            // RTC
            if((port & 0x9F) == 0x9F && conf.cmos)
            {
                if(!(port & 0x20))
                    return cmos_read();
            }

            // IDE
            if((p1 & 0x9F) == 0x8B && (conf.ide_scheme == IDE_PROFI))
            {
                if(p1 & 0x40) // cs1
                {
                    if (p1 & 0x20)
                        return comp.ide_read;
                    port >>= 8;
                    goto read_hdd;
                }
            }
          }
          else
          {
              // BDI ports
              if((p1 & 0x83) == 0x03)
                  return comp.wd.in((p1 & 0x60) | 0x1F);  // WD93 ports
              if((p1 & 0xE3) == ((comp.pDFFD & 0x20) ? 0xA3 : 0xE3))
                  return comp.wd.in(0xFF);                // port FF
          }
      }

      if(conf.mem_model == MM_QUORUM /* && !(comp.p00 & Q_TR_DOS) */) // cpm ports
      {
          if((p1 & 0xFC) == 0x80) // 80, 81, 82, 83
          {
              p1 = u8(((p1 & 3) << 5) | 0x1F);
              return comp.wd.in(p1);
          }
      }
          // 1F = 0001|1111b
          // 3F = 0011|1111b
          // 5F = 0101|1111b
          // 7F = 0111|1111b
          // DF = 1101|1111b ïîðò ìûøè
          // FF = 1111|1111b
      else if ((p1 & 0x9F) == 0x1F || p1 == 0xFF) // 1F, 3F, 5F, 7F, FF
          return comp.wd.in(p1);
   }
   else // íå dos
   {
       if(((port & 0xA3) == 0xA3) && (conf.ide_scheme == IDE_DIVIDE))
       {
           if((port & 0xFF) == 0xA3)
           {
               comp.ide_hi_byte_r ^= 1;
               if(!comp.ide_hi_byte_r)
               {
                   return comp.ide_read;
               }
           }
           else
           {
               comp.ide_hi_byte_r = 0;
           }
           port >>= 2;
           goto read_hdd;
       }


       if (!(port & 6) && (conf.ide_scheme == IDE_NEMO || conf.ide_scheme == IDE_NEMO_A8))
       {
          unsigned hi_byte = (conf.ide_scheme == IDE_NEMO)? (port & 1) : (port & 0x100);
          if(hi_byte)
              return comp.ide_read;
          comp.ide_read = 0xFF;
          if((port & 0x18) == 0x08)
              return ((port & 0xE0) == 0xC0)? hdd.read(8) : 0xFF; // CS1=0,CS0=1,reg=6
          if((port & 0x18) != 0x10)
              return 0xFF; // invalid CS0,CS1
          goto read_hdd_5;
       }
   }


   if (((conf.mem_model != MM_ATM3) && !(port & 0x20)) ||
       ((conf.mem_model == MM_ATM3) && (p1 == 0x1F || p1 == 0xDF)))
   { // kempstons
      port = (port & 0xFFFF) | 0xFA00; // A13,A15 not used in decoding
      if ((port == 0xFADF || port == 0xFBDF || port == 0xFFDF) && conf.input.mouse == 1)
      { // mouse
         input.mouse_joy_led |= 1;
         if (port == 0xFBDF)
             return input.kempston_mx();
         if (port == 0xFFDF)
             return input.kempston_my();
         return input.mbuttons;
      }
      input.mouse_joy_led |= 2;
      unsigned char res = (conf.input.kjoy)? input.kjoy : 0xFF;
      if (conf.mem_model == MM_SCORP || conf.mem_model == MM_PROFSCORP)
         res = (res & 0x1F) | (comp.wd.in(0xFF) & 0xE0);
      return res;
   }

   // fuller joystick
   if((p1 == 0x7F) && conf.input.fjoy)
   {
       input.mouse_joy_led |= 2;
       return  input.fjoy;
   }

   // port #FE
   bool pFE;

   // scorp  xx1xxx10 (sc16)
   if((conf.mem_model == MM_SCORP || conf.mem_model == MM_PROFSCORP))
       pFE = ((port & 0x23) == (0xFE & 0x23)) && !(comp.flags & CF_DOSPORTS);
   else if(conf.mem_model == MM_QUORUM) // 1xx11xx0
       pFE = ((port & 0x99) == (0xFE & 0x99));
   else // others xxxxxxx0
       pFE = !(port & 1);

   if (pFE)
   {
      if ((cpu.pc & 0xFFFF) == 0x0564 && bankr[0][0x0564]==0x1F && conf.tape_autostart && comp.tape.stopped)
          start_tape();
      u8 val = input.read(u8(port >> 8));
      if (conf.mem_model == MM_ATM450)
          val = (val & 0x7F) | atm450_z(cpu.t);
      return val;
   }

   if ((port & 0x8202) == (0x7FFD & 0x8202) && (conf.mem_model == MM_ATM710 || conf.ide_scheme == IDE_ATM))
   { // ATM-2 IDE+DAC/ADC
      unsigned char irq = 0x40;
      if (conf.ide_scheme == IDE_ATM) irq = (hdd.read_intrq() & 0x40);
      return irq + 0x3F;
   }

   // 0001xxxxxxxxxx0x (bcig4) // 1FFD
   // 0010xxxxxxxxxx0x (bcig4) // 2FFD
   // 0011xxxxxxxxxx0x (bcig4) // 3FFD
   if((port & ((3 << 14) | 2)) == 0 && conf.mem_model == MM_PLUS3)
   {
       unsigned Idx = (port >> 12) & 3;
       switch(Idx)
       {
       case 2: // 2FFD
           return Upd765.in(Idx);
       case 3: // 3FFD
           return Upd765.in(Idx);
       }
   }

   if ((unsigned char)port == 0xFD && conf.sound.ay_scheme >= AY_SCHEME_SINGLE)
   {
      if((conf.sound.ay_scheme == AY_SCHEME_CHRV) && (conf.sound.ay_chip == (SNDCHIP::CHIP_YM2203)) && (tfmstatuson0 == 0))
          return 0x7f /*always ready*/; //Alone Coder 0.36.6
      if ((port & 0xC0FF) != 0xC0FD) return 0xFF;
      unsigned n_ay = (conf.sound.ay_scheme == AY_SCHEME_QUADRO)? (port >> 12) & 1 : comp.active_ay;
      // else FxFD - read selected AY register
      if (conf.input.mouse == 2 && ay[n_ay].get_activereg() == 14) { input.mouse_joy_led |= 1; return input.aymouse_rd(); }
      return ay[n_ay].read();
   }

//   if ((port & 0x7F) == 0x7B) { // FB/7B
   if ((port & 0x04) == 0x00)
   { // FB/7B //Alone Coder 0.36.6 (for MODPLAYi)
      if (conf.mem_model == MM_ATM450)
      {
         comp.aFB = (unsigned char)port;
         set_banks();
      }
      else if (conf.cache)
      {
         comp.flags &= ~CF_CACHEON;
         if (port & 0x80) comp.flags |= CF_CACHEON;
         set_banks();
      }
      return 0xFF;
   }

   if (conf.cmos && ((comp.pEFF7 & EFF7_CMOS) || conf.mem_model == MM_ATM3))
   {
      unsigned mask = (conf.mem_model == MM_ATM3 && (comp.flags & CF_DOSPORTS)) ? ~0x100U : 0xFFFF;
      if(port == (0xBFF7 & mask))
          return cmos_read();
   }

   if ((port & 0xF8FF) == 0xF8EF && modem.open_port)
       return modem.read((port >> 8) & 7);

   if (conf.portff && ((port & 0xFF) == 0xFF))
   {
      update_screen();
      if (vmode != 2) return 0xFF; // ray is not in paper
      unsigned ula_t = (cpu.t+temp.border_add) & temp.border_and;
      return temp.base[vcurr->atr_offs + (ula_t - vcurr[-1].next_t)/4];
   }
   return 0xFF;
}

unsigned char in(unsigned port)
{
   unsigned char spectranet_value;
   if (spectranet_port_read(port, spectranet_value))
       return spectranet_value;
   brk_port_val = in1(port);
   if ((port & 0xFF) >= 0x40 && (port & 0xFF) <= 0x4D)
   {
      FILE *trace = fopen("C:\\Temp\\Project131_zxbus_io_trace.txt", "a");
      if (trace)
      {
         fprintf(trace, "IN  port=%04X model=%d result=%02X\r\n",
            port & 0xFFFF, (int)conf.mem_model, brk_port_val);
         fclose(trace);
      }
   }
   return brk_port_val;
}

#undef in_trdos
#undef out_trdos
