; Project140 - automatic Spectranet TNFS mount and directory listing.
; BOOT.B starts this BASIC program from TR-DOS.
; The URL must include the TNFS protocol prefix: tnfs://hostname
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
        DB      PRINT, 34, "CONNECTING TO TNFS...", 34, $0D
line30_len EQU $-line30

        DB      0,40
        DW      line40_len
line40:
        ; Use the known-good public TNFS endpoint and the complete URL form.
        DB      "%mount ", "0", $0E, $00, $00, $00, $00, $00
        DB      ",", 34, "tnfs://tnfs.millhill.org", 34, $0D
line40_len EQU $-line40

        DB      0,50
        DW      line50_len
line50:
        DB      PRINT, 34, "TNFS MOUNT OK - ROOT DIRECTORY:", 34, $0D
line50_len EQU $-line50

        DB      0,60
        DW      line60_len
line60:
        ; BASEXT %cat lists the mounted TNFS current directory.
        DB      "%cat", $0D
line60_len EQU $-line60

        DB      0,70
        DW      line70_len
line70:
        ; Empty filename is the ROM-defined shorthand for boot.zx.
        ; Load the remote BASIC boot program, then execute it.
        DB      "%load ", 34, 34, $0D
line70_len EQU $-line70

        DB      0,80
        DW      line80_len
line80:
        DB      $F7, $0D           ; RUN
line80_len EQU $-line80

        DB      $80
basic_program_end:

        SAVETRD "SpectranetConnect.TRD", "boot.B", basic_program, basic_program_end-basic_program, 10
        SAVETRD "SpectranetConnect.TRD", "CONNECT.B", basic_program, basic_program_end-basic_program, 10
