; Project140: unattended Spectranet TNFS boot
; TR-DOS auto-starts boot.B, which executes the BASIC program below.
; The original Spectranet ROM then performs the normal TNFS mount and
; loads/runs the server's boot.zx via %load "".
;
; Target server: tnfs.millhill.org (confirmed to provide /boot.zx).
; No keyboard input is required after starting the emulator.

        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetTNFSBoot.TRD"

        ORG $6000

; Spectrum BASIC line format:
;   line number (big endian), body length (little endian), body, 0Dh
; CLEAR is stored as its BASIC token ($FD). Spectranet extension commands
; are kept as text, exactly as they are entered at the BASIC prompt.

basic_loader:
        DB $00,$0A
        DW line10_end-line10
line10:
        DB $FD,"32767",$0E,$00,$00,$7F,$FF,$00,$0D
line10_end:

        DB $00,$14
        DW line20_end-line20
line20:
        DB "%mount 0,",34,"tnfs.millhill.org",34,$0D
line20_end:

        DB $00,$1E
        DW line30_end-line30
line30:
        DB "%fs 0",$0D
line30_end:

        DB $00,$28
        DW line40_end-line40
line40:
        DB "%load ",34,34,$0D
line40_end:

        DB $80
basic_loader_end:

        SAVETRD "SpectranetTNFSBoot.TRD","boot.B",basic_loader,basic_loader_end-basic_loader,10
