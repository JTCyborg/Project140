AS ?= z80-unknown-coff-as
LD ?= z80-unknown-coff-ld
ROOT := ../..
SRC := $(ROOT)/tools/spectranet-src
ASFLAGS := -I$(SRC)/include
LDFLAGS := -T $(SRC)/modules/modules.ld -Map httpview.module.map
OBJS := vectors.o httpview.o
.PHONY: all clean
all: httpview.module
httpview.module: $(OBJS)
	$(LD) -o $@ $(OBJS) $(LDFLAGS)
%.o: %.asm
	$(AS) $(ASFLAGS) $< -o $@
clean:
	rm -f $(OBJS) httpview.module httpview.module.map
