; Project140 - launch the public tnfs.markround.com Spectranet site.
; Separate from zx.star.is and the known-good Mill Hill connectivity test.
        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetMarkround.TRD"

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
        DB      PRINT, 34, "PROJECT140 - MARKROUND TNFS", 34, $0D
line20_len EQU $-line20

        DB      0,30
        DW      line30_len
line30:
        DB      PRINT, 34, "MOUNTING TNFS SITE...", 34, $0D
line30_len EQU $-line30

        DB      0,40
        DW      line40_len
line40:
        DB      "%mount ", "0", $0E, $00, $00, $00, $00, $00
        DB      ",", 34, "tnfs://tnfs.markround.com/", 34, $0D
line40_len EQU $-line40

        DB      0,50
        DW      line50_len
line50:
        ; The TNFS site provides boot.zx; %load "" starts its menu.
        DB      "%load ", 34, 34, $0D
line50_len EQU $-line50

        DB      0,60
        DW      line60_len
line60:
        DB      $F7, $0D
line60_len EQU $-line60

        DB      $80
basic_program_end:

        SAVETRD "SpectranetMarkround.TRD", "boot.B", basic_program, basic_program_end-basic_program, 10
        SAVETRD "SpectranetMarkround.TRD", "MARKRND.B", basic_program, basic_program_end-basic_program, 10
