; Project140 - automatic Spectranet TNFS browser startup.
; Builds a TR-DOS disk containing BOOT.B. RESET=DOS starts this BASIC
; program automatically; no BASIC commands need to be typed.
;
; The Spectranet BASEXT module provides the %mount command:
;   %mount 0,"zx.star.is"
;
        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetConnect.TRD"

        ORG     $6000
CLEAR       EQU     $FD
PRINT       EQU     $F5

basic_program:
        DB      0,10
        DW      line10_len
line10:
        DB      CLEAR, "32767", $0E, $00, $00, $7F, $FF, $00, $0D
line10_len EQU $-line10

        DB      0,20
        DW      line20_len
line20:
        DB      PRINT, 34, "PROJECT140 - SPECTRANET", 34, $0D
line20_len EQU $-line20

        DB      0,30
        DW      line30_len
line30:
        DB      PRINT, 34, "CONNECTING TO TNFS BROWSER...", 34, $0D
line30_len EQU $-line30

        DB      0,40
        DW      line40_len
line40:
        ; Do not store the RST 8 error code in the BASIC line.
        ; The Spectrum ROM supplies error code 0Bh on the RST 8 stack;
        ; ZX_CH_ADD must still point directly at the '%' in "%mount".
        DB      "%mount ", "0", $0E, $00, $00, $00, $00, $00
        DB      ",", 34, "zx.star.is", 34, $0D
line40_len EQU $-line40

        DB      0,50
        DW      line50_len
line50:
        ; Load and run the remote boot.zx from zx.star.is. This is the
        ; public-domain zx.star.is TNFS browser, which lets the user browse
        ; remote TNFS sites and select TAP/SNA programs.
        DB      "%load ", 34, 34, $0D
line50_len EQU $-line50

        DB      0,50
        DW      line50_status_len
line50_status:
        DB      PRINT, 34, "TNFS MOUNT OK - LOADING BROWSER...", 34, $0D
line50_status_len EQU $-line50_status

        DB      0,60
        DW      line60_len
line60:
        ; Load the server's boot.zx entry point (the TNFS browser).
        DB      "%load ", 34, 34, $0D
line60_len EQU $-line60

        DB      $80
basic_program_end:

        SAVETRD "SpectranetConnect.TRD", "boot.B", basic_program, basic_program_end-basic_program, 10
        SAVETRD "SpectranetConnect.TRD", "CONNECT.B", basic_program, basic_program_end-basic_program, 10
