; Project140 Spectranet test program
; Builds a bootable TR-DOS image with BOOT.B autostart loader.
; The loader loads SPNETTST.C at 8000h and starts it.

        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetTest.TRD"

        ORG $8000
START:
        di
        xor a
        out (254),a
        ld hl,MSG
PRINT:
        ld a,(hl)
        or a
        jr z,EFTEST
        rst $10
        inc hl
        jr PRINT
; Send a separate diagnostic message to the emulator's Port #EF logger.
EFTEST:
        ld hl,EFMSG
EFLOOP:
        ld a,(hl)
        or a
        jr z,W5100TEST
        out ($EF),a
        inc hl
        jr EFLOOP

; -------------------------------------------------------------------------
; W5100 register and socket-state smoke test.
; The W5100 register block is physical page 40h, selected into page A
; at 1000h. Socket 0 registers begin at offset 0400h.
; -------------------------------------------------------------------------
W5100TEST:
        ld a,$40
        ld bc,$003B
        out (c),a               ; page A = W5100 register page
        ld a,($1022)            ; VERSIONR
        cp $51
        jr nz,W5100FAIL

        ; Check a writable common register.
        ld a,$C0
        ld ($1001),a            ; GAR[0]
        ld a,($1001)
        cp $C0
        jr nz,W5100FAIL

        ; Open socket 0 in TCP mode and verify INIT status.
        ld a,$01
        ld ($1400),a            ; Sn_MR = TCP
        ld a,$C3
        ld ($1404),a            ; Sn_PORT = 50000
        ld a,$50
        ld ($1405),a
        ld a,$01
        ld ($1401),a            ; Sn_CR = OPEN
        ld a,($1403)            ; Sn_SR
        cp $13
        jr nz,W5100FAIL

        ; Close socket 0 and verify CLOSED status.
        ld a,$10
        ld ($1401),a            ; Sn_CR = CLOSE
        ld a,($1403)
        or a
        jr nz,W5100FAIL

        ld hl,W5100OK
        call EFPRINT
        jr HALT

W5100FAIL:
        ld hl,W5100ERR
        call EFPRINT

HALT:
        ei
STOP:
        halt
        jr STOP

EFPRINT:
        ld a,(hl)
        or a
        ret z
        inc hl
        out ($EF),a
        jr EFPRINT

MSG:
        db 13,10,"PROJECT140 SPECTRANET TEST",13,10
        db "BOOT.B LOADER: OK",13,10
        db "READY FOR HARDWARE TESTS",13,10,0

EFMSG:
        db "PROJECT140 PORT EF TEST",13,10
        db "TR-DOS PROGRAM OUT EF: OK",13,10,0

W5100OK:
        db "W5100 REGISTERS AND SOCKET OPEN/CLOSE: OK",13,10,0
W5100ERR:
        db "W5100 REGISTER TEST: FAIL",13,10,0

ProgramEnd:
        ASSERT ProgramEnd <= $B000

; -------------------------------------------------------------------------
; -------------------------------------------------------------------------
; TR-DOS BASIC autostart loader.
; Copied from the working Project138 loader:
;   - BASIC program is assembled at 6000h (not B000h)
;   - first line is CLEAR 32767 only
;   - lines 20 and 30 use the same tokenized numeric format
; -------------------------------------------------------------------------
        ORG     $6000
CLEAR       EQU $FD
LOAD        EQU $EF
CODE        EQU $AF
REM         EQU $EA
RANDOMIZE   EQU $F9
USR         EQU $C0

basic_loader:
        DB      0,10
        DW      l10_len
l10:    DB      CLEAR, "32767", $0E, $00, $00, $7F, $FF, $00, $0D
l10_len EQU     $-l10

        DB      0,20
        DW      l20_len
l20:    DB      RANDOMIZE, USR, "15619", $0E, $00, $00
        DW      15619
        DB      0, $3A, REM, $3A, "LOAD ", 34, "SPNETTST", 34, " CODE 32768", $0D
l20_len EQU     $-l20

        DB      0,30
        DW      l30_len
l30:    DB      RANDOMIZE, USR, "32768", $0E, $00, $00
        DW      32768
        DB      $0D
l30_len EQU     $-l30

        DB      $80
basic_loader_end:

        SAVETRD "SpectranetTest.TRD","boot.B",basic_loader,basic_loader_end-basic_loader,10
        SAVETRD "SpectranetTest.TRD","SPNETTST.C",$8000,ProgramEnd-$8000
