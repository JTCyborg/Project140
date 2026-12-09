; Project140 - launch the public zx.star.is Spectranet TNFS browser.
; This disk deliberately keeps the known-good Mill Hill smoke-test disk separate.
        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetZXStar.TRD"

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
        DB      PRINT, 34, "PROJECT140 - ZX.STAR.IS", 34, $0D
line20_len EQU $-line20

        DB      0,30
        DW      line30_len
line30:
        DB      PRINT, 34, "MOUNTING TNFS BROWSER...", 34, $0D
line30_len EQU $-line30

        DB      0,40
        DW      line40_len
line40:
        DB      "%mount ", "0", $0E, $00, $00, $00, $00, $00
        DB      ",", 34, "tnfs://zx.star.is/", 34, $0D
line40_len EQU $-line40

        DB      0,50
        DW      line50_len
line50:
        ; The server supplies boot.zx; the Spectranet ROM loads it via %load "".
        DB      "%load ", 34, 34, $0D
line50_len EQU $-line50

        DB      0,60
        DW      line60_len
line60:
        DB      $F7, $0D
line60_len EQU $-line60

        DB      $80
basic_program_end:

        SAVETRD "SpectranetZXStar.TRD", "boot.B", basic_program, basic_program_end-basic_program, 10
        SAVETRD "SpectranetZXStar.TRD", "ZXSTAR.B", basic_program, basic_program_end-basic_program, 10
