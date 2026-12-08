; Project140 ROM-resident HTTP viewer, Flash page 06, ROM ID FC.
.section vectors
        defb 0xAA,0xFC
        defw F_init
        defw 0xFFFF,0xFFFF,0xFFFF,0xFFFF,0xFFFF
        defw STR_IDENT
        ret
.data
STR_IDENT:
        defb "Project140 HTTP viewer",0
