RISCV_PREFIX ?= riscv64-unknown-elf-

CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_PREFIX)objdump

BUILD_DIR := build
TARGET    := chip8_menu
ELF       := $(BUILD_DIR)/$(TARGET).elf
BIN       := $(BUILD_DIR)/$(TARGET).bin
MAP       := $(BUILD_DIR)/$(TARGET).map

FATFS_DIR := ../third_party/fatfs/source
SD_UART_DEBUG ?= 0

SRCS := \
  src/start.S \
  src/main.c \
  src/sd_card.c \
  src/fatfs_diskio.c \
  src/string.c \
  $(FATFS_DIR)/ff.c \
  $(FATFS_DIR)/ffunicode.c

OBJS := $(foreach s,$(SRCS),$(BUILD_DIR)/$(basename $(notdir $(s))).o)

CFLAGS := \
  -march=rv32im -mabi=ilp32 \
  -O2 -g3 \
  -ffreestanding -fno-builtin \
  -ffunction-sections -fdata-sections \
  -MMD -MP \
  -Wall -Wextra \
  -DSD_UART_DEBUG=$(SD_UART_DEBUG) \
  -I. -I$(FATFS_DIR)

LDFLAGS := \
  -T link.ld \
  -nostdlib \
  -Wl,--gc-sections \
  -Wl,-Map,$(MAP)

.PHONY: all clean docker docker-image
all: toolchain $(BIN)

toolchain:
	@command -v "$(CC)" >/dev/null 2>&1 || ( \
	  echo "riscv toolchain not found: $(CC)"; \
	  echo "Run: make docker"; \
	  exit 1; \
	)

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/%.o: src/%.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: $(FATFS_DIR)/%.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: src/%.S | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c -o $@ $<

$(ELF): $(OBJS) link.ld
	$(CC) $(CFLAGS) $(OBJS) $(LDFLAGS) -o $@

$(BIN): $(ELF)
	$(OBJCOPY) -O binary $< $@
	$(OBJDUMP) -d $< > $(BUILD_DIR)/$(TARGET).disasm.txt

clean:
	rm -rf $(BUILD_DIR)

# Docker build helper. This avoids installing the riscv toolchain on the host.
DOCKER_IMAGE ?= fpga-chip8-riscv-fw:bookworm

docker-image:
	@# Newer Docker versions may default to the buildx "docker-container" driver,
	@# which requires --load for the image to be runnable via `docker run`.
	@if docker buildx version >/dev/null 2>&1; then \
	  docker buildx build --load -t $(DOCKER_IMAGE) -f Dockerfile .; \
	else \
	  docker build -t $(DOCKER_IMAGE) -f Dockerfile .; \
	fi

docker: docker-image
	docker run --rm -v "$(CURDIR)/..:/repo" -w /repo/firmware $(DOCKER_IMAGE) make

-include $(OBJS:.o=.d)
