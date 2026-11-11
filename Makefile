# linuxpe — 三架构维护盘构建
#
# 用法:
#   sudo -E make            # 全流程（rootfs → initrd → grub → iso → usb）
#   sudo -E make rootfs     # 只重建某个阶段
#   sudo -E make ARCH=x86_64 initrd
#
# 环境变量:
#   WORK  中间产物目录（默认 ~/linuxpe-work）
#   ARCH  单架构操作时指定
#   SIZE  USB 镜像大小（默认 640M）

SHELL := /bin/bash
ARCHES ?= x86_64 aarch64 loongarch64
ARCH   ?= x86_64
SIZE   ?= 640M

export WORK

.PHONY: all rootfs initrd grub iso usb clean distclean help

all: rootfs initrd grub iso usb

rootfs:
	@for a in $(ARCHES); do \
		echo "=== rootfs $$a ==="; \
		./scripts/01-build-rootfs.sh $$a || exit 1; \
	done

initrd:
	@for a in $(ARCHES); do \
		echo "=== initrd $$a ==="; \
		./scripts/02-build-initrd.sh $$a || exit 1; \
	done

grub:
	./scripts/03-build-grub.sh $(ARCHES)

iso:
	./scripts/04-build-iso.sh all

usb:
	./scripts/05-mk-usb-img.sh $(SIZE) $(ARCHES)

# 单架构快捷方式
one:
	./scripts/01-build-rootfs.sh $(ARCH)
	./scripts/02-build-initrd.sh $(ARCH)

clean:
	rm -rf $(WORK)/build $(WORK)/out

distclean: clean
	rm -rf $(WORK)/repo $(WORK)/dl dist

help:
	@echo "目标: all rootfs initrd grub iso usb one clean distclean"
	@echo "变量: ARCHES='$(ARCHES)'  ARCH=$(ARCH)  SIZE=$(SIZE)  WORK=$(WORK)"
