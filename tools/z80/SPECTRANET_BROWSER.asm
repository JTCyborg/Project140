; Project140 - interactive Spectranet TNFS browser.
; BASIC extension tokens (%mount, %cat, %cd, %load, %tapein, %loadsnap)
; are interpreted by the installed Spectranet ROM.
        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetBrowser.TRD"

        ORG     $6000
PRINT   EQU     $F5
INPUT   EQU     $EE
IF      EQU     $FA
THEN    EQU     $CB
GOTO    EQU     $EC
STOP    EQU     $E2
RUN     EQU     $F7

browser_program:
        DB      0,10
        DW      l10e-l10
l10:    DB      $FD,"32767",$0D
l10e:
        DB      0,20
        DW      l20e-l20
l20:    DB      PRINT,34,"PROJECT140 TNFS BROWSER",34,$0D
l20e:
        DB      0,30
        DW      l30e-l30
l30:    DB      PRINT,34,"CONNECTING TO TNFS...",34,$0D
l30e:
        DB      0,40
        DW      l40e-l40
l40:    DB      "%mount ","0",$0E,$00,$00,$00,$00,$00,",",34,"tnfs://tnfs.millhill.org",34,$0D
l40e:
        DB      0,50
        DW      l50e-l50
l50:    DB      PRINT,34,"TNFS DIRECTORY:",34,$0D
l50e:
        DB      0,60
        DW      l60e-l60
l60:    DB      "%cat",$0D
l60e:
        DB      0,70
        DW      l70e-l70
l70:    DB      PRINT,34,"D=DIR L=BASIC T=TAP S=SNA Q=QUIT",34,$0D
l70e:
        DB      0,80
        DW      l80e-l80
l80:    DB      INPUT,34,"ACTION",34,";","a$",$0D
l80e:
        DB      0,90
        DW      l90e-l90
l90:    DB      IF,"a$=",34,"Q",34,$C5,"a$=",34,"q",34,THEN,STOP,$0D
l90e:
        DB      0,100
        DW      l100e-l100
l100:   DB      IF,"a$=",34,"D",34,$C5,"a$=",34,"d",34,THEN,GOTO,"300",$0D
l100e:
        DB      0,110
        DW      l110e-l110
l110:   DB      IF,"a$=",34,"L",34,$C5,"a$=",34,"l",34,THEN,GOTO,"400",$0D
l110e:
        DB      0,120
        DW      l120e-l120
l120:   DB      IF,"a$=",34,"T",34,$C5,"a$=",34,"t",34,THEN,GOTO,"500",$0D
l120e:
        DB      0,130
        DW      l130e-l130
l130:   DB      IF,"a$=",34,"S",34,$C5,"a$=",34,"s",34,THEN,GOTO,"600",$0D
l130e:
        DB      0,140
        DW      l140e-l140
l140:   DB      PRINT,34,"UNKNOWN OPTION",34,$0D
l140e:
        DB      0,150
        DW      l150e-l150
l150:   DB      GOTO,"50",$0D
l150e:
        DB      0,300
        DW      l300e-l300
l300:   DB      INPUT,34,"DIRECTORY (.. PARENT)",34,";","n$",$0D
l300e:
        DB      0,310
        DW      l310e-l310
l310:   DB      "%cd ","n$",$0D
l310e:
        DB      0,320
        DW      l320e-l320
l320:   DB      GOTO,"50",$0D
l320e:
        DB      0,400
        DW      l400e-l400
l400:   DB      INPUT,34,"BASIC FILE NAME",34,";","n$",$0D
l400e:
        DB      0,410
        DW      l410e-l410
l410:   DB      "%load ","n$",$0D
l410e:
        DB      0,420
        DW      l420e-l420
l420:   DB      RUN,$0D
l420e:
        DB      0,500
        DW      l500e-l500
l500:   DB      INPUT,34,"TAP FILE NAME",34,";","n$",$0D
l500e:
        DB      0,510
        DW      l510e-l510
l510:   DB      "%tapein ","n$",$0D
l510e:
        DB      0,520
        DW      l520e-l520
l520:   DB      $EF,34,34,$0D             ; LOAD ""
l520e:
        DB      0,600
        DW      l600e-l600
l600:   DB      INPUT,34,"SNA FILE NAME",34,";","n$",$0D
l600e:
        DB      0,610
        DW      l610e-l610
l610:   DB      "%loadsnap ","n$",$0D
l610e:
        DB      $80
browser_program_end:

        SAVETRD "SpectranetBrowser.TRD", "boot.B", browser_program, browser_program_end-browser_program, 10
        SAVETRD "SpectranetBrowser.TRD", "BROWSER.B", browser_program, browser_program_end-browser_program, 10
